---
name: "fastapi-async-production"
description: "Build high-concurrency FastAPI and Pydantic v2 backends without event-loop stalls, connection leaks, or loose payload parsing. Use when writing async Python APIs, managing httpx/asyncpg pools via lifespan, or standardizing RFC 9457 errors."
version: "1.0.0"
category: "05-backend-api-data"
tags: ["fastapi", "python", "pydantic-v2", "asyncio", "asyncpg", "httpx", "rfc9457"]
globs: ["**/*.py", "**/pyproject.toml"]
---

# Production FastAPI & Pydantic v2 Async Architecture

## When to Activate
- Building or refactoring FastAPI services, async dependencies, middleware, or webhook ingestion routes.
- Managing shared database pools (`asyncpg`, SQLAlchemy `AsyncEngine`) and outbound HTTP clients (`httpx.AsyncClient`).
- Defining strict Pydantic v2 request/response DTOs, cursor-based pagination, and standardized API error contracts.
- Diagnosing p99 latency spikes, starved Uvicorn event loops, or exhausted TCP sockets under concurrency.

## Why Default LLM Output Fails
- **Blocking the asyncio event loop:** LLMs routinely call synchronous libraries (`requests.post`, `time.sleep`, sync `psycopg2`, sync `boto3`, or CPU-heavy hashing/parsing) inside `async def` handlers, freezing every concurrent request on that Uvicorn worker until the blocking call returns.
- **Per-request `httpx.AsyncClient()` instantiation:** Creating `async with httpx.AsyncClient() as client:` inside a hot route discards TCP connection pools and TLS handshakes on every call, exhausting ephemeral OS ports under load.
- **Deprecated lifecycle & Pydantic v1 idioms:** Generating `@app.on_event("startup")`, `class Config: orm_mode = True`, `.dict()`, and permissive models that silently ignore unexpected attacker-supplied JSON keys.
- **Slow `OFFSET` pagination & ad-hoc error payloads:** Returning `{"error": str(e)}` with leaked internal exception strings and `LIMIT/OFFSET` pagination that degrades linearly as tables grow.

## Production Patterns

### 1. `lifespan` Resource Pooling (`httpx.AsyncClient` + SQLAlchemy `AsyncEngine`)
Initialize bounded HTTP and database pools once inside an `@asynccontextmanager` `lifespan` hook, enforce explicit connect/read/pool timeouts, and tear them down cleanly on `SIGTERM`.

```python
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Annotated

import httpx
from fastapi import Depends, FastAPI, Request
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker, create_async_engine


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    engine: AsyncEngine = create_async_engine(
        app.state.database_url,
        pool_size=10,
        max_overflow=10,
        pool_timeout=5.0,
        pool_recycle=1800,
        pool_pre_ping=True,
    )
    app.state.db_session_factory = async_sessionmaker(engine, expire_on_commit=False)
    app.state.http_client = httpx.AsyncClient(
        timeout=httpx.Timeout(connect=2.0, read=8.0, write=5.0, pool=2.0),
        limits=httpx.Limits(max_connections=100, max_keepalive_connections=30),
        follow_redirects=False,
    )
    try:
        yield
    finally:
        await app.state.http_client.aclose()
        await engine.dispose()

async def get_db(request: Request) -> AsyncIterator[AsyncSession]:
    async with request.app.state.db_session_factory() as session:
        yield session

async def get_http(request: Request) -> httpx.AsyncClient:
    return request.app.state.http_client

DbSessionDep = Annotated[AsyncSession, Depends(get_db)]
HttpClientDep = Annotated[httpx.AsyncClient, Depends(get_http)]
```

### 2. Strict Pydantic v2 DTOs, Keyset Cursor Pagination & RFC 9457 Errors
Forbid undeclared fields on all inbound request schemas (`extra="forbid"`), paginate feeds with opaque `(created_at, id)` cursors, and emit structured RFC 9457 `application/problem+json` responses.

```python
import base64
import json
from datetime import datetime
from uuid import UUID

from fastapi import APIRouter, FastAPI, HTTPException, Query, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import and_, or_, select

router = APIRouter(prefix="/v1/documents", tags=["documents"])


class CreateDocumentRequest(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    title: str = Field(min_length=1, max_length=160)
    content_markdown: str = Field(min_length=1, max_length=100_000)

class DocumentItem(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: UUID
    title: str
    created_at: datetime

class CursorPage(BaseModel):
    items: list[DocumentItem]
    next_cursor: str | None

def encode_cursor(created_at: datetime, row_id: UUID) -> str:
    payload = json.dumps({"ts": created_at.isoformat(), "id": str(row_id)}).encode()
    return base64.urlsafe_b64encode(payload).decode()

def decode_cursor(raw: str) -> tuple[datetime, UUID]:
    try:
        data = json.loads(base64.urlsafe_b64decode(raw.encode()))
        return datetime.fromisoformat(data["ts"]), UUID(data["id"])
    except Exception as exc:
        raise HTTPException(status_code=400, detail="Malformed pagination cursor") from exc


@router.get("", response_model=CursorPage)
async def list_documents(
    db: DbSessionDep,
    cursor: Annotated[str | None, Query(max_length=256)] = None,
    limit: Annotated[int, Query(ge=1, le=100)] = 25,
) -> CursorPage:
    stmt = select(DocumentModel).order_by(DocumentModel.created_at.desc(), DocumentModel.id.desc()).limit(limit + 1)
    if cursor:
        cursor_ts, cursor_id = decode_cursor(cursor)
        stmt = stmt.where(
            or_(
                DocumentModel.created_at < cursor_ts,
                and_(DocumentModel.created_at == cursor_ts, DocumentModel.id < cursor_id),
            )
        )
    rows = list((await db.scalars(stmt)).all())
    has_more = len(rows) > limit
    page_rows = rows[:limit]
    next_cur = encode_cursor(page_rows[-1].created_at, page_rows[-1].id) if has_more else None
    return CursorPage(items=[DocumentItem.model_validate(r) for r in page_rows], next_cursor=next_cur)


def register_problem_details(app: FastAPI) -> None:
    @app.exception_handler(HTTPException)
    async def http_problem_handler(request: Request, exc: HTTPException) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            media_type="application/problem+json",
            content={
                "type": f"https://httpstatuses.com/{exc.status_code}",
                "title": "Request Error",
                "status": exc.status_code,
                "detail": exc.detail,
                "instance": str(request.url.path),
                "request_id": request.headers.get("x-request-id"),
            },
        )
```

## Hard Rules (NEVER)
1. **NEVER** call synchronous I/O (`requests`, `urllib`, `time.sleep`, sync SQLAlchemy `Session`, sync `boto3`, or blocking file reads) inside an `async def` route or dependency; use async clients or offload unavoidable sync calls via `fastapi.concurrency.run_in_threadpool`.
2. **NEVER** instantiate `httpx.AsyncClient()` or database engines per request; share a single pooled instance via `lifespan`.
3. **NEVER** accept inbound request bodies with default permissive Pydantic settings; enforce `ConfigDict(extra="forbid")` and explicit `max_length` / numeric bounds on every field.
4. **NEVER** return ORM model instances directly without an explicit `response_model` / Read DTO (prevents accidental serialization of password hashes, internal flags, or lazy-load `MissingGreenlet` crashes).
5. **NEVER** leak raw `str(exc)` stack details on unhandled `500` errors; log the traceback server-side with `request_id` and return a generic RFC 9457 `500` payload.

## Verification Gate
- Run the test suite under `PYTHONASYNCIODEBUG=1` (loop slow-callback threshold `<= 0.05s`) to catch accidental event-loop stalls.
- Grep `async def` modules for banned blocking primitives (`requests\.`, `time\.sleep`, `Session\(`, `urlopen`) before merging.
- Verify unknown JSON keys passed to `POST`/`PATCH` routes return `422 Unprocessable Entity` and errors return `Content-Type: application/problem+json`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)

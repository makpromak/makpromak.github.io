---
name: "hybrid-rag-pgvector"
description: "Build production PostgreSQL hybrid RAG combining pgvector HNSW cosine search and BM25/tsvector lexical retrieval via SQL Reciprocal Rank Fusion (RRF k=60), breadcrumb chunking, reranking, and citations."
version: "1.0.0"
category: "02-rag-voice-telegram"
tags: ["rag", "pgvector", "hybrid-search", "rrf", "postgresql", "reranking"]
globs: ["**/rag/**/*.ts", "**/rag/**/*.py", "**/retrieval/**/*", "**/*.sql"]
---

# Hybrid pgvector + BM25 RRF Retrieval & Reranking

## When to Activate
Activate this skill when designing or optimizing Retrieval-Augmented Generation (RAG) pipelines on PostgreSQL (`pgvector`), ingestion chunkers, multi-tenant document search, cross-encoder reranking stages, or grounded citation verification.

## Why Default LLM Output Fails
- **Dense-only blindness on exact tokens:** Pure cosine vector queries (`ORDER BY embedding <=> $1 LIMIT 5`) miss exact error codes (`ECONNRESET`), SKU numbers, API flag names, legal section IDs, and proper nouns that lexical full-text search hits immediately.
- **Orphaned fixed-character chunks:** Naive `text.slice(0, 1000)` splitters sever markdown tables and strip section headings, producing orphaned paragraphs like *"It defaults to 30 seconds"* with zero clue *what* "It" refers to.
- **Silent HNSW recall collapse under `WHERE` filters:** In `pgvector`, a restrictive `WHERE tenant_id = $1` filter applied against a default `hnsw.ef_search = 40` graph scan without `hnsw.iterative_scan` can return fewer than `k` rows even when matching documents exist.
- **Raw score addition bug:** Summing unnormalized cosine similarity (`0.78`) and `ts_rank_cd` (`0.04` to `12.5`) directly corrupts ranking because the two distributions sit on incompatible, non-linear scales — **Reciprocal Rank Fusion (`k = 60`)** fuses ranks cleanly without fragile score calibration.

## Production Patterns

### 1. PostgreSQL Schema, HNSW Index & Single-Roundtrip Hybrid RRF (`k = 60`) SQL
```sql
CREATE EXTENSION IF NOT EXISTS vector;

CREATE TABLE IF NOT EXISTS rag_chunks (
  chunk_id        TEXT PRIMARY KEY,
  tenant_id       UUID NOT NULL,
  doc_id          TEXT NOT NULL,
  section_path    TEXT NOT NULL,
  content         TEXT NOT NULL,
  content_sha256  TEXT NOT NULL,
  embedding       vector(1536) NOT NULL,
  search_tsv      tsvector GENERATED ALWAYS AS (
    setweight(to_tsvector('simple', coalesce(section_path, '')), 'A') ||
    setweight(to_tsvector('english', coalesce(content, '')), 'B')
  ) STORED,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, content_sha256)
);

CREATE INDEX IF NOT EXISTS idx_rag_chunks_tenant ON rag_chunks (tenant_id);
CREATE INDEX IF NOT EXISTS idx_rag_chunks_tsv ON rag_chunks USING gin (search_tsv);
CREATE INDEX IF NOT EXISTS idx_rag_chunks_hnsw
  ON rag_chunks USING hnsw (embedding vector_cosine_ops)
  WITH (m = 16, ef_construction = 64);

-- Run inside a transaction before querying so filtered HNSW scans never starve recall (pgvector 0.8+):
-- SET LOCAL hnsw.ef_search = 80;
-- SET LOCAL hnsw.iterative_scan = 'relaxed_order';

WITH dense_hits AS (
  SELECT chunk_id, ROW_NUMBER() OVER (ORDER BY embedding <=> $2::vector) AS dense_rank
  FROM rag_chunks WHERE tenant_id = $1::uuid
  ORDER BY embedding <=> $2::vector LIMIT 60
),
lexical_hits AS (
  SELECT chunk_id,
         ROW_NUMBER() OVER (ORDER BY ts_rank_cd(search_tsv, websearch_to_tsquery('english', $3), 32) DESC) AS lex_rank
  FROM rag_chunks
  WHERE tenant_id = $1::uuid AND search_tsv @@ websearch_to_tsquery('english', $3)
  ORDER BY ts_rank_cd(search_tsv, websearch_to_tsquery('english', $3), 32) DESC LIMIT 60
),
rrf_fused AS (
  SELECT COALESCE(d.chunk_id, l.chunk_id) AS chunk_id, d.dense_rank, l.lex_rank,
         (COALESCE(1.0 / (60 + d.dense_rank), 0.0) + COALESCE(1.0 / (60 + l.lex_rank), 0.0)) AS rrf_score
  FROM dense_hits d FULL OUTER JOIN lexical_hits l ON d.chunk_id = l.chunk_id
)
SELECT c.chunk_id, c.doc_id, c.section_path, c.content, f.dense_rank, f.lex_rank, f.rrf_score
FROM rrf_fused f JOIN rag_chunks c ON c.chunk_id = f.chunk_id
ORDER BY f.rrf_score DESC LIMIT 40;
```

### 2. Breadcrumb-Contextualized Chunker, Cross-Encoder Rerank & Citation Verifier
Prepend the document title and active Markdown heading breadcrumb onto every chunk before embedding and indexing, rerank the top `40` RRF candidates down to `top 8` with a Cross-Encoder, and verify every `[chunk_id]` cited in the final answer exists in the retrieved set.

```typescript
import crypto from "node:crypto";

export interface PreparedChunk {
  chunkId: string;
  sectionPath: string;
  contextualizedText: string;
  contentSha256: string;
}

export function chunkMarkdownWithBreadcrumbs(
  docId: string,
  docTitle: string,
  markdown: string,
  maxChars = 1800,
  overlapChars = 260,
): PreparedChunk[] {
  const headings: string[] = [docTitle];
  const blocks = markdown.split(/\n{2,}/);
  const chunks: PreparedChunk[] = [];
  let buffer = "";

  const flush = () => {
    const body = buffer.trim();
    if (!body) return;
    const sectionPath = headings.filter(Boolean).join(" > ");
    const contextualizedText = `[Source: ${sectionPath}]\n${body}`;
    const contentSha256 = crypto.createHash("sha256").update(contextualizedText).digest("hex");
    chunks.push({
      chunkId: `${docId}:${contentSha256.slice(0, 12)}`,
      sectionPath,
      contextualizedText,
      contentSha256,
    });
  };

  for (const rawBlock of blocks) {
    const hMatch = rawBlock.match(/^(#{1,3})\s+(.+)$/);
    if (hMatch) {
      flush();
      buffer = "";
      const depth = hMatch[1].length;
      headings.splice(depth, headings.length - depth, hMatch[2].trim());
      continue;
    }
    if (buffer.length + rawBlock.length + 2 > maxChars && buffer.length > 0) {
      flush();
      buffer = buffer.slice(Math.max(0, buffer.length - overlapChars)) + "\n\n" + rawBlock;
    } else {
      buffer = buffer ? `${buffer}\n\n${rawBlock}` : rawBlock;
    }
  }
  flush();
  return chunks;
}

export function verifyGroundedCitations(answerText: string, allowedChunkIds: ReadonlySet<string>) {
  const matches = [...answerText.matchAll(/\[([a-zA-Z0-9_:-]{4,64})\]/g)].map((m) => m[1]);
  const hallucinatedIds = matches.filter((id) => !allowedChunkIds.has(id));
  return {
    isGrounded: hallucinatedIds.length === 0 && matches.length > 0,
    citedIds: [...new Set(matches)],
    hallucinatedIds,
  };
}
```

## Hard Rules (NEVER)
1. **NEVER** add or average raw cosine similarity scores directly with `ts_rank` / BM25 scores — fuse ranked lists via Reciprocal Rank Fusion (`1 / (60 + rank)`) before Cross-Encoder reranking.
2. **NEVER** create an HNSW index with mismatched operator classes (e.g., `vector_l2_ops` index queried with `<=>` cosine distance causes PostgreSQL to fall back silently to a full sequential scan!).
3. **NEVER** filter `tenant_id` or ACL permissions *after* vector/lexical retrieval in application code; always enforce `WHERE tenant_id = $1` inside both SQL CTE legs with `hnsw.iterative_scan` enabled.
4. **NEVER** embed naked body paragraphs stripped of their parent document title and section heading hierarchy.
5. **NEVER** ship citations to end users without checking that every cited `[chunk_id]` resolves to the current query's authorized candidate set.

## Verification Gate
- Run `EXPLAIN (ANALYZE, BUFFERS)` on the Hybrid RRF SQL query and confirm both `Index Scan using idx_rag_chunks_hnsw` and `Bitmap Index Scan on idx_rag_chunks_tsv` execute (`0` `Seq Scan` on tables `> 10k` rows).
- Benchmark exact-token queries (error codes, version strings, IDs) against pure dense search and confirm `Recall@10` lifts on exact lexical matches.
- Pass a synthetic LLM answer containing a fabricated `[doc_999:deadbeef1234]` citation into `verifyGroundedCitations()` and assert `isGrounded === false`.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)

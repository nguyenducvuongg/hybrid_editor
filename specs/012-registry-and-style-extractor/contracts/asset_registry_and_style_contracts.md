# Contracts: Asset Registry & Style Profile (`specs/012`, `schemaVersion: 1`)

## 1. Security & Validation Rules (Trust Boundaries)

1. **`relativePath` / `previewRelativePath` (No Path Traversal):**
   - MUST be non-empty.
   - MUST NOT start with `/` or `~` or contain `\\`.
   - When split on `/`, NO component may equal `..` or `.`.
2. **`sha256` Integrity:**
   - Every `AssetEntry` MUST carry an exact 64-character lowercase/uppercase ASCII hex SHA-256 digest, except when the parent `AssetManifest.origin == .builtIn`, where `"builtin"` is accepted for procedural/bundled defaults.
3. **`AssetManifest` & `TemplateDescriptor` Invariants:**
   - `schemaVersion == 1`.
   - `AssetManifest.entries` IDs MUST be unique and non-empty.
   - `TemplateDescriptor` MUST have `frameRate > 0`, `defaultDurationSec > 0`, unique non-empty slot/item IDs, `startTimeSec >= 0`, `minDurationSec > 0`, and `maxDurationSec >= minDurationSec` when present.
4. **Data Isolation (`I5`):**
   - `HybridStorage.vaultRoot` = `HybridStorage.subdir("vault")`
   - `HybridStorage.cachesRoot` = `HybridStorage.subdir("caches")`
   - `HybridStorage.assetCatalogDBURL` = `HybridStorage.vaultRoot.appendingPathComponent("catalog.sqlite")`

---

## 2. SQLite3 WAL + FTS5 Schema (`catalog.sqlite`)

```sql
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS asset_packs (
    pack_id         TEXT PRIMARY KEY,
    name            TEXT NOT NULL,
    version         TEXT NOT NULL,
    origin          TEXT NOT NULL,
    author          TEXT NOT NULL DEFAULT '',
    license         TEXT NOT NULL DEFAULT '',
    root_path       TEXT NOT NULL,
    installed_at    INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS assets (
    rowid           INTEGER PRIMARY KEY AUTOINCREMENT,
    asset_id        TEXT NOT NULL UNIQUE,
    pack_id         TEXT NOT NULL REFERENCES asset_packs(pack_id) ON DELETE CASCADE,
    project_id      TEXT,
    domain          TEXT NOT NULL,
    kind            TEXT NOT NULL,
    name            TEXT NOT NULL,
    name_folded     TEXT NOT NULL,
    summary         TEXT NOT NULL DEFAULT '',
    summary_folded  TEXT NOT NULL DEFAULT '',
    tags_text       TEXT NOT NULL DEFAULT '',
    tags_folded     TEXT NOT NULL DEFAULT '',
    relative_path   TEXT NOT NULL,
    preview_path    TEXT,
    sha256          TEXT NOT NULL,
    file_size_bytes INTEGER NOT NULL DEFAULT 0,
    duration_sec    REAL,
    bpm             REAL,
    aspect_ratio    TEXT,
    template_cat    TEXT,
    slot_count      INTEGER,
    metadata_json   TEXT NOT NULL DEFAULT '{}',
    usage_count     INTEGER NOT NULL DEFAULT 0,
    is_favorite     INTEGER NOT NULL DEFAULT 0,
    updated_at      INTEGER NOT NULL
);

CREATE VIRTUAL TABLE IF NOT EXISTS assets_fts USING fts5(
    name_folded,
    tags_folded,
    summary_folded,
    kind UNINDEXED,
    content='assets',
    content_rowid='rowid',
    tokenize='unicode61 remove_diacritics 2'
);
```

Triggers `assets_ai`, `assets_ad`, `assets_au` keep `assets_fts` synchronized automatically; searches use `VietnameseTextNormalizer.safeFTSQuery(_:)` and rank with `bm25(assets_fts, 4.0, 2.5, 1.0)`.

---

## 3. MCP Tool Contracts (`v2.1` Expansion: `CP-1.1` & `CP-1.2`)

| Tool | Milestone | Input Parameters | Output Guarantees |
| :--- | :---: | :--- | :--- |
| `search_resources` | `CP-1.1` | `query: String`, `kind: String?`, `domain: String?`, `aspectRatio: String?`, `limit: Int?` | Deterministic FTS5 matches (Vietnamese `đ -> d` folded) with lightweight metadata; read-only, no timeline lock needed. |
| `get_resource_manifest` | `CP-1.1` | `assetId: String` | Full `AssetEntry` + `TemplateDescriptor` slots or `STYLE.md` text if applicable; structured error if missing. |
| `extract_video_style` | `CP-1.2` | `referencePath: String`, `useVLM: Bool?`, `name: String?` | Runs `StyleAnalyzer` off `@MainActor`, writes `Vault/styles/<id>/`, indexes in `AssetRegistry`, returns `StyleProfile` + `STYLE.md` path. |
| `list_style_profiles` | `CP-1.2` | `includeExploreInstalled: Bool?` | Lists all `.styleProfile` entries registered in `AssetRegistry`. |

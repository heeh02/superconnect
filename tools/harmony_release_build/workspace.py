"""Compatibility facade for release source, dependency, material, and secret workspaces."""

from harmony_release_build.materials import (
    MaterialSnapshot,
    close_material,
    remove_secret_copies,
    sanitize_raw_log,
    snapshot_material,
    verify_material_snapshot,
    wipe_material_snapshot,
    verify_original_material,
    wipe_secret_file,
)
from harmony_release_build.source_workspace import (
    archive_clean_commit,
    checkout_clean_commit,
    require_clean_source,
    stage_dependencies,
    verify_dependencies,
    verify_source_snapshot,
)

__all__ = [
    "MaterialSnapshot", "archive_clean_commit", "checkout_clean_commit", "close_material", "remove_secret_copies",
    "require_clean_source", "sanitize_raw_log", "snapshot_material", "stage_dependencies",
    "verify_dependencies", "verify_material_snapshot", "verify_original_material", "verify_source_snapshot",
    "wipe_material_snapshot",
    "wipe_secret_file",
]

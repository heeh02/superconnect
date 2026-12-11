"""Clean Git archive and lock-bound no-symlink dependency staging."""
from __future__ import annotations
import hashlib, io, json, os, shutil, stat, subprocess, tarfile
from pathlib import Path, PurePosixPath
from typing import Any, Sequence
from harmony_device_debug.workspace import tree_identity
from harmony_release_build.contracts import hash_file, reject

DENIED_SOURCE_COMPONENTS = {"build", ".cxx", "oh_modules", ".hvigor"}
GENERATED_PREFIXES = (
    ".build/", "harmony/build/", "harmony/entry/build/", "harmony/.hvigor/",
    "harmony/oh_modules/", "harmony/entry/oh_modules/",
)
ALLOWED_MUTATIONS = {"harmony/build-profile.json5", "harmony/entry/build-profile.json5"}

def _git(repo: Path, *arguments: str) -> str:
    try:
        result = subprocess.run(
            ["/usr/bin/git", "-C", str(repo), *arguments], check=False,
            capture_output=True, text=True, stdin=subprocess.DEVNULL, close_fds=True,
            env={"HOME": "/tmp", "LANG": "C", "LC_ALL": "C",
                 "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
        )
    except OSError: reject("source-git-failed")
    if result.returncode != 0: reject("source-git-failed")
    return result.stdout.rstrip("\r\n")

def require_clean_source(repo: Path, expected_sha: str) -> dict[str, str]:
    head, tree = _git(repo, "rev-parse", "HEAD"), _git(repo, "rev-parse", "HEAD^{tree}")
    resolved = _git(repo, "rev-parse", "--verify", expected_sha + "^{commit}")
    resolved_tree = _git(repo, "rev-parse", "--verify", expected_sha + "^{tree}")
    status = _git(repo, "status", "--porcelain=v1", "--untracked-files=all")
    if head != expected_sha or resolved != expected_sha or tree != resolved_tree or status:
        reject("source-not-clean-exact-head")
    return {"gitSha": head, "gitTree": tree}

def _member_path(name: str) -> PurePosixPath:
    value = PurePosixPath(name)
    if value.is_absolute() or not value.parts or ".." in value.parts or "" in value.parts:
        reject("source-archive-path")
    return value

def archive_clean_commit(
    repo: Path, expected_sha: str, expected_tree: str, destination: Path
) -> dict[str, Any]:
    if destination.exists() or destination.is_symlink(): reject("source-destination-not-new")
    resolved = _git(repo, "rev-parse", "--verify", expected_sha + "^{commit}")
    resolved_tree = _git(repo, "rev-parse", "--verify", expected_sha + "^{tree}")
    if resolved != expected_sha or resolved_tree != expected_tree:
        reject("source-commit-binding")
    try:
        result = subprocess.run(
            ["/usr/bin/git", "-C", str(repo), "archive", "--format=tar", expected_sha],
            check=False, capture_output=True, stdin=subprocess.DEVNULL, close_fds=True,
            env={"HOME": "/tmp", "LANG": "C", "LC_ALL": "C",
                 "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
        )
    except OSError: reject("source-archive-failed")
    if result.returncode != 0 or not result.stdout: reject("source-archive-failed")
    destination.mkdir(mode=0o700)
    files: dict[str, dict[str, Any]] = {}
    try:
        with tarfile.open(fileobj=io.BytesIO(result.stdout), mode="r:") as archive:
            for member in archive.getmembers():
                relative, target = _member_path(member.name), destination / member.name
                if member.isdir():
                    target.mkdir(mode=0o700, parents=True, exist_ok=True); continue
                if not member.isfile() or member.size < 0: reject("source-archive-member")
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                source = archive.extractfile(member)
                if source is None: reject("source-archive-member")
                raw = source.read()
                if len(raw) != member.size: reject("source-archive-member")
                mode = 0o700 if member.mode & 0o111 else 0o600
                descriptor = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
                with os.fdopen(descriptor, "wb") as output: output.write(raw)
                files[relative.as_posix()] = {
                    "sha256": hashlib.sha256(raw).hexdigest(),
                    "executable": bool(member.mode & 0o111),
                }
    except (OSError, tarfile.TarError): reject("source-archive-extract")
    for path in (destination / "harmony").rglob("*"):
        relative = path.relative_to(destination / "harmony")
        if any(item in DENIED_SOURCE_COMPONENTS for item in relative.parts):
            reject("source-archive-ignored-input")
    rows = ["%s\0%s\0%d\n" % (name, value["sha256"], value["executable"])
            for name, value in sorted(files.items())]
    if (
        _git(repo, "rev-parse", "--verify", expected_sha + "^{commit}") != expected_sha
        or _git(repo, "rev-parse", "--verify", expected_sha + "^{tree}") != expected_tree
    ):
        reject("source-commit-binding")
    return {
        "gitSha": expected_sha, "gitTree": expected_tree,
        "archiveSha256": hashlib.sha256(result.stdout).hexdigest(),
        "manifestSha256": hashlib.sha256("".join(rows).encode()).hexdigest(),
        "fileCount": len(files), "files": files,
    }


def checkout_clean_commit(
    repo: Path, expected_sha: str, expected_tree: str, destination: Path
) -> dict[str, str]:
    """Create an isolated checkout whose HEAD cannot follow the live repository."""
    if destination.exists() or destination.is_symlink(): reject("source-destination-not-new")
    environment = {
        "HOME": "/tmp", "LANG": "C", "LC_ALL": "C",
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    }
    try:
        cloned = subprocess.run(
            ["/usr/bin/git", "clone", "--quiet", "--no-checkout", "--no-tags", "--shared",
             "--", str(repo), str(destination)],
            check=False, capture_output=True, stdin=subprocess.DEVNULL, close_fds=True,
            env=environment,
        )
        if cloned.returncode != 0:
            reject("source-checkout-failed")
        checked_out = subprocess.run(
            ["/usr/bin/git", "-C", str(destination), "checkout", "--quiet", "--detach", expected_sha],
            check=False, capture_output=True, stdin=subprocess.DEVNULL, close_fds=True,
            env=environment,
        )
    except OSError:
        reject("source-checkout-failed")
    if checked_out.returncode != 0:
        reject("source-checkout-failed")
    destination.chmod(0o700)
    identity = require_clean_source(destination, expected_sha)
    if identity["gitTree"] != expected_tree:
        reject("source-commit-binding")
    return identity

def verify_source_snapshot(root: Path, manifest: dict[str, Any]) -> None:
    files = manifest["files"]
    for relative, expected in files.items():
        if relative in ALLOWED_MUTATIONS: continue
        path = root / relative
        try: status = path.lstat()
        except OSError: reject("source-snapshot-changed")
        if path.is_symlink() or not stat.S_ISREG(status.st_mode): reject("source-snapshot-changed")
        if hash_file(path) != expected["sha256"]: reject("source-snapshot-changed")
    for path in root.rglob("*"):
        if path.is_symlink(): reject("source-snapshot-symlink")
        if not path.is_file(): continue
        relative = path.relative_to(root).as_posix()
        if relative in files or any(relative.startswith(item) for item in GENERATED_PREFIXES): continue
        reject("source-snapshot-unexpected-file")

def _strict_json(path: Path, code: str) -> dict[str, Any]:
    def unique(pairs: Sequence[tuple[str, Any]]) -> dict[str, Any]:
        result = {}
        for key, value in pairs:
            if key in result: reject(code)
            result[key] = value
        return result
    try: document = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)
    except (OSError, UnicodeError, json.JSONDecodeError): reject(code)
    if not isinstance(document, dict): reject(code)
    return document

def _registry_integrities(document: dict[str, Any], code: str) -> dict[str, str]:
    packages = document.get("packages")
    if not isinstance(packages, dict): reject(code)
    result = {}
    for name, value in packages.items():
        if not isinstance(name, str) or not isinstance(value, dict): reject(code)
        if value.get("registryType") == "ohpm" or name.startswith("@ohos/"):
            integrity = value.get("integrity")
            if not isinstance(integrity, str) or not integrity.startswith("sha512-"): reject(code)
            result[name] = integrity
    return result

def _lock_binding(cache: dict[str, Any], root: dict[str, Any], entry: dict[str, Any]) -> None:
    root_registry = _registry_integrities(root, "dependency-root-lock")
    if _registry_integrities(cache, "dependency-cache-lock") != root_registry:
        reject("dependency-lock-binding")
    cache_packages, entry_packages = cache.get("packages"), entry.get("packages")
    if not isinstance(cache_packages, dict) or not isinstance(entry_packages, dict):
        reject("dependency-lock-binding")
    cache_local = {key: value for key, value in cache_packages.items() if key not in root_registry}
    if set(cache_local) != {"libsuperconnect.so@file:entry/src/main/cpp/types/libsuperconnect"}:
        reject("dependency-cache-unaccounted-package")
    if set(entry_packages) != {"libsuperconnect.so@src/main/cpp/types/libsuperconnect"}:
        reject("entry-dependency-lock")
    value = next(iter(entry_packages.values()))
    if not isinstance(value, dict) or value.get("name") != "libsuperconnect.so" \
            or value.get("resolved") != "src/main/cpp/types/libsuperconnect" \
            or value.get("registryType") != "local": reject("entry-dependency-lock")

def _safe_source(root: Path) -> None:
    resolved_root = root.resolve()
    for path in root.rglob("*"):
        try: status = path.lstat()
        except OSError: reject("dependency-cache-file")
        if stat.S_ISLNK(status.st_mode):
            target = path.resolve()
            try: target.relative_to(resolved_root)
            except ValueError: reject("dependency-cache-symlink")
            if not target.exists(): reject("dependency-cache-symlink")
        elif not stat.S_ISDIR(status.st_mode) and not stat.S_ISREG(status.st_mode):
            reject("dependency-cache-file")
        if status.st_uid != os.geteuid() or stat.S_IMODE(status.st_mode) & 0o022:
            reject("dependency-cache-owner-mode")

def _copy_dereferenced(source: Path, destination: Path) -> dict[str, Any]:
    before = tree_identity(source); _safe_source(source)
    try: shutil.copytree(source, destination, symlinks=False, copy_function=shutil.copy2)
    except OSError: reject("dependency-copy")
    if any(path.is_symlink() for path in destination.rglob("*")): reject("dependency-stage-symlink")
    after = tree_identity(source)
    if after != before: reject("dependency-source-changed")
    return {"sourceTree": before, "stagedTree": tree_identity(destination)}

def stage_dependencies(cache: Path, hvigor_cache: Path, source_root: Path, temporary_root: Path) -> dict[str, Any]:
    root_lock, entry_lock = (
        source_root / "harmony/oh-package-lock.json5",
        source_root / "harmony/entry/oh-package-lock.json5",
    )
    cache_lock = cache / ".ohpm/lock.json5"
    _lock_binding(_strict_json(cache_lock, "dependency-cache-lock"),
                  _strict_json(root_lock, "dependency-root-lock"),
                  _strict_json(entry_lock, "entry-dependency-lock"))
    root_evidence = _copy_dereferenced(cache, source_root / "harmony/oh_modules")
    entry_source = source_root / "harmony/entry/src/main/cpp/types/libsuperconnect"
    entry_destination = source_root / "harmony/entry/oh_modules/libsuperconnect.so"
    entry_destination.parent.mkdir(mode=0o700, parents=True)
    entry_evidence = _copy_dereferenced(entry_source, entry_destination)
    staged_hvigor = temporary_root / "hvigor-user-home"; staged_hvigor.mkdir(mode=0o700)
    hvigor_evidence = _copy_dereferenced(
        hvigor_cache / "wrapper", staged_hvigor / "wrapper"
    )
    return {
        "root": root_evidence, "entry": entry_evidence, "hvigor": hvigor_evidence,
        "rootLockSha256": hash_file(root_lock), "entryLockSha256": hash_file(entry_lock),
        "cacheLockSha256": hash_file(cache_lock),
        "hvigorToolchainLockSha256": hash_file(source_root / "release/TOOLCHAINS.lock.json"),
        "status": "LOCAL_LOCK_BOUND_NO_SYMLINK_STAGE",
        "networkIsolation": "NOT_ENFORCED_LOCAL_BOUND",
        "stagedHvigorHome": staged_hvigor,
    }

def verify_dependencies(cache: Path, hvigor_cache: Path, source_root: Path, evidence: dict[str, Any]) -> None:
    checks = (
        (tree_identity(cache), evidence["root"]["sourceTree"]),
        (tree_identity(hvigor_cache / "wrapper"), evidence["hvigor"]["sourceTree"]),
        (tree_identity(source_root / "harmony/oh_modules"), evidence["root"]["stagedTree"]),
        (tree_identity(source_root / "harmony/entry/oh_modules/libsuperconnect.so"),
         evidence["entry"]["stagedTree"]),
        (tree_identity(evidence["stagedHvigorHome"] / "wrapper"), evidence["hvigor"]["stagedTree"]),
    )
    if any(actual != expected for actual, expected in checks): reject("dependency-tree-changed")

"""Local-bound Rust and DevEco tool environment plus selected input evidence."""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path
from typing import Any

from harmony_device_debug.workspace import tree_identity
from harmony_release_build.contracts import ToolPaths, hash_file, reject


def rust_environment(
    tool_paths: ToolPaths, root: Path, rustup: Path, rustup_home: Path
) -> dict[str, str]:
    return {
        "HOME": str(root / "home"), "TMPDIR": str(root / "tmp"),
        "LANG": "C", "LC_ALL": "C", "PYTHONDONTWRITEBYTECODE": "1",
        "PATH": "%s:%s:/usr/bin:/bin:/usr/sbin:/sbin" % (
            tool_paths.node.parent, rustup.parent
        ),
        "RUSTUP_HOME": str(rustup_home),
        "DEVECO_SDK_HOME": str(tool_paths.hvigor.parents[3] / "sdk"),
        "JAVA_HOME": str(tool_paths.java.parent.parent),
        "NODE_HOME": str(tool_paths.node.parent.parent),
    }


def tool_evidence(paths: ToolPaths, rustup: Path) -> dict[str, Any]:
    deveco = paths.hvigor.parents[3]
    native = deveco / "sdk/default/openharmony/native"
    jbr = paths.java.parent.parent
    selected_files = {
        **paths.__dict__,
        "python": Path(sys.executable).resolve(strict=True),
        "git": Path("/usr/bin/git"),
        "zsh": Path("/bin/zsh"),
        "bash": Path("/bin/bash"),
        "env": Path("/usr/bin/env"),
        "tar": Path("/usr/bin/tar"),
        "file": Path("/usr/bin/file"),
        "xcrun": Path("/usr/bin/xcrun"),
        "rustup": rustup.resolve(strict=True),
        "clang": native / "llvm/bin/clang-15",
        "clangxx": native / "llvm/bin/clang++",
        "lld": native / "llvm/bin/ld.lld",
        "llvmAr": native / "llvm/bin/llvm-ar",
        "llvmObjdump": native / "llvm/bin/llvm-objdump",
        "cmake": native / "build-tools/cmake/bin/cmake",
        "ninja": native / "build-tools/cmake/bin/ninja",
        "jdkModules": jbr / "lib/modules",
        "jdkRelease": jbr / "release",
        "nativePackage": native / "oh-uni-package.json",
        "toolchainPackage": deveco / "sdk/default/openharmony/toolchains/oh-uni-package.json",
    }
    rust_tools = {}
    for name in ("cargo", "rustc", "rustdoc"):
        result = subprocess.run(
            [str(rustup), "which", "--toolchain", "1.97.1", name],
            check=False, capture_output=True, text=True, stdin=subprocess.DEVNULL,
            close_fds=True,
        )
        path = Path(result.stdout.strip())
        if result.returncode != 0:
            reject("rust-toolchain-binding")
        rust_tools[name] = hash_file(path)
    return {
        "files": {name: hash_file(path.resolve(strict=True))
                  for name, path in selected_files.items()},
        "trees": {
            "hvigor": tree_identity(deveco / "tools/hvigor/hvigor"),
            "hvigorOhosPlugin": tree_identity(deveco / "tools/hvigor/hvigor-ohos-plugin"),
        },
        "rustToolchain": rust_tools,
        "scope": "SELECTED_TRANSITIVE_INPUTS_LOCAL_HASH_BOUND",
        "unbound": [
            "host-kernel", "python-stdlib-and-dynamic-libraries",
            "os-userland-tools-outside-selected-files",
            "DevEco-SDK-files-outside-selected-tools",
        ],
    }

#!/usr/bin/env python3
"""Execute the production picker-cancel binding and composition stop bodies on host effects."""

from __future__ import annotations

import argparse
from pathlib import Path
import os
import platform
import subprocess
import tempfile
import textwrap


ROOT = Path(__file__).resolve().parents[2]
PIPELINE = ROOT / "ipados/Sources/SuperconnectIPadAdapter/IPadSourceMediaPipeline.swift"
COMPOSITION = ROOT / "ipados/App/IPadSourceComposition.swift"
BINDING = ROOT / "ipados/App/IPadSourceConnectionComposition.swift"


def method_body(source: Path, marker: str, after: str | None = None) -> str:
    text = source.read_text(encoding="utf-8")
    search_start = text.index(after) if after is not None else 0
    start = text.index(marker, search_start)
    opening = text.index("{", start)
    depth = 0
    for offset in range(opening, len(text)):
        if text[offset] == "{":
            depth += 1
        elif text[offset] == "}":
            depth -= 1
            if depth == 0:
                return textwrap.dedent(text[opening + 1 : offset]).strip()
    raise RuntimeError(f"unterminated method: {marker}")


def binding_expression(source: Path) -> str:
    text = source.read_text(encoding="utf-8")
    start = text.index("        createdCapture.onCancel = ")
    opening = text.index("{", start)
    depth = 0
    for offset in range(opening, len(text)):
        if text[offset] == "{":
            depth += 1
        elif text[offset] == "}":
            depth -= 1
            if depth == 0:
                return text[opening : offset + 1]
    raise RuntimeError("createdCapture.onCancel binding is unterminated")


def harness(pipeline_body: str, stop_body: str, binding: str) -> str:
    return textwrap.dedent(
        f"""
        import Foundation

        final class Session: @unchecked Sendable {{
            var closeCalls = 0
            func close() {{ closeCalls += 1 }}
        }}
        final class Transport: @unchecked Sendable {{
            var cancelCalls = 0
            func cancel() {{ cancelCalls += 1 }}
        }}
        final class Recovery: @unchecked Sendable {{
            var disconnectCalls = 0
            func userDisconnected() throws {{ disconnectCalls += 1 }}
        }}
        final class CaptureToken: @unchecked Sendable {{
            var terminalCalls = 0
            func terminal() {{ terminalCalls += 1 }}
        }}

        @MainActor
        final class PipelineOwner {{
            let handlerLock = NSLock()
            var cancellationHandler: (@Sendable () -> Void)?
            var stopToIdleCalls = 0
            var stopAllowed: Bool

            init(stopAllowed: Bool) {{ self.stopAllowed = stopAllowed }}
            func stopToIdle(onlyIfAwaitingPicker: Bool) -> Bool {{
                precondition(onlyIfAwaitingPicker)
                stopToIdleCalls += 1
                return stopAllowed
            }}
            func captureCancelled() {{
        {textwrap.indent(pipeline_body, '        ')}
            }}
        }}

        @MainActor
        final class CompositionOwner {{
            var session: Session? = Session()
            var transport: Transport? = Transport()
            var connectionRecovery: Recovery? = Recovery()
            var recoveryDiscoveryGeneration: UInt64? = 1
            var recoveryAttempt: UInt64? = 2
            var recoverySession: UInt64? = 3
            var recoveryTimers = [UInt64: DispatchWorkItem]()
            var selectedEndpoint: String? = "receiver"
            var captureRequested = true
            var captureStarted = true
            var capture: CaptureToken? = CaptureToken()
            var onFinishedCalls = 0
            var onFinished: (() -> Void)?
            var finishedContinuation: CheckedContinuation<Void, Never>?

            func cancelRecoveryTimers() {{ recoveryTimers.removeAll() }}
            func waitForFinished(_ trigger: () -> Void) async {{
                await withCheckedContinuation {{
                    (continuation: CheckedContinuation<Void, Never>) in
                    finishedContinuation = continuation
                    trigger()
                }}
            }}
            func stop() {{
        {textwrap.indent(stop_body, '        ')}
            }}
            func cancellationBinding(createdCapture: CaptureToken) -> (@Sendable () -> Void) {{
                return {binding}
            }}
        }}

        @main
        @MainActor
        enum CancellationCheck {{
            static func main() async {{
                let pending = PipelineOwner(stopAllowed: true)
                let composition = CompositionOwner()
                composition.onFinished = {{
                    composition.onFinishedCalls += 1
                    composition.finishedContinuation?.resume()
                    composition.finishedContinuation = nil
                }}
                let capture = composition.capture!
                pending.cancellationHandler = composition.cancellationBinding(createdCapture: capture)
                await composition.waitForFinished {{ pending.captureCancelled() }}
                precondition(pending.stopToIdleCalls == 1)
                precondition(composition.selectedEndpoint == nil)
                precondition(composition.session == nil && composition.transport == nil)
                precondition(composition.capture == nil)
                precondition(!composition.captureRequested && !composition.captureStarted)
                precondition(composition.onFinishedCalls == 1)
                precondition(capture.terminalCalls == 1)

                let active = PipelineOwner(stopAllowed: false)
                let activeComposition = CompositionOwner()
                let activeCapture = activeComposition.capture!
                active.cancellationHandler = {{
                    preconditionFailure("active-stream picker cancel propagated")
                }}
                active.captureCancelled()
                precondition(active.stopToIdleCalls == 1)
                precondition(activeComposition.selectedEndpoint != nil)
                precondition(activeComposition.onFinishedCalls == 0)
                precondition(activeCapture.terminalCalls == 0)
                print("ipados_source_cancellation_ok cleanup=1 onFinished=1 active_stream_preserved=1")
            }}
        }}
        """
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--developer-dir",
        default=os.environ.get("DEVELOPER_DIR", "/Applications/Xcode-beta.app/Contents/Developer"),
    )
    args = parser.parse_args()
    developer = Path(args.developer_dir)
    swiftc = developer / "Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    sdk = developer / "Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk"
    host_arch = platform.machine()
    if host_arch not in {"arm64", "x86_64"} or not swiftc.is_file() or not sdk.is_dir():
        print("NOT_EXECUTED: supported host Swift toolchain unavailable")
        return 77

    pipeline_body = method_body(PIPELINE, "    private func captureCancelled() {")
    stop_body = method_body(
        COMPOSITION,
        "    func stop() {",
        after="final class IPadLiveSourceComposition",
    )
    binding = binding_expression(BINDING)
    with tempfile.TemporaryDirectory(prefix="sc-ipados-cancel-") as directory:
        root = Path(directory)
        source = root / "CancellationCheck.swift"
        output = root / "check"
        source.write_text(harness(pipeline_body, stop_body, binding), encoding="utf-8")
        compile_result = subprocess.run(
            [
                str(swiftc),
                "-swift-version",
                "6",
                "-warnings-as-errors",
                "-strict-concurrency=complete",
                "-parse-as-library",
                "-target",
                f"{host_arch}-apple-macos13.0",
                "-sdk",
                str(sdk),
                str(source),
                "-o",
                str(output),
            ],
            text=True,
            capture_output=True,
            timeout=30,
        )
        if compile_result.returncode != 0:
            print(compile_result.stdout, end="")
            print(compile_result.stderr, end="")
            return compile_result.returncode
        try:
            run_result = subprocess.run(
                [str(output)], text=True, capture_output=True, timeout=10
            )
        except subprocess.TimeoutExpired:
            print("RED: cancellation callback did not complete within 10 seconds")
            return 1
        print(run_result.stdout, end="")
        print(run_result.stderr, end="")
        return run_result.returncode


if __name__ == "__main__":
    raise SystemExit(main())

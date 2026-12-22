#!/usr/bin/env python3
"""macOS: python3 Tests/run_batch_rename_regression.py

Compile the production batch rename engine and run it on generated files in a
temporary directory. No app launch or third-party dependencies are required.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='foldervision-rename-tests-') as directory:
    directory = Path(directory)
    source = directory / 'main.swift'
    source.write_text((root / 'FlowVision/Sources/Common/BatchRenameEngine.swift').read_text()
                      + (root / 'Tests/BatchRenameRegression.swift').read_text())
    executable = directory / 'batch-rename-regression'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-module-cache-path', str(directory / 'ModuleCache'), str(source), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)

#!/usr/bin/env python3
"""macOS: python3 Tests/run_detail_list_regression.py

Compile the production texts and column arrangement of the detail list and check them. No app launch or third-party dependencies are required.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='foldervision-detail-tests-') as directory:
    directory = Path(directory)
    source = directory / 'main.swift'
    source.write_text((root / 'FlowVision/Sources/Common/DetailListFormat.swift').read_text()
                      + (root / 'Tests/DetailListRegression.swift').read_text())
    executable = directory / 'detail-list-regression'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-module-cache-path', str(directory / 'ModuleCache'), str(source), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)

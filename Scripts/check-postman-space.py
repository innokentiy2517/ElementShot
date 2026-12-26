#!/usr/bin/env python3
"""Check the rendered window bounds and Space delivery in an isolated Postman."""
import argparse
import re
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "dist/ElementShotKeyCheck.app"
MEASURE = ROOT / "Tests/Postman/MeasureBorder.swift"


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def rectangle(text, prefix):
    match = re.search(re.escape(prefix) + r"\(([^)]+)\)", text)
    require(match, f"Missing {prefix} in {text}")
    return tuple(map(float, match[1].split(",")))


def check(display, pid, logs):
    border = logs / "MeasureBorder"
    subprocess.run(["xcrun", "swiftc", "-O", "-parse-as-library", "-module-cache-path",
                    str(ROOT / ".build/postman-check/ModuleCache"), str(MEASURE), "-o", str(border)],
                   check=True)

    def send(op, panels):
        with tempfile.NamedTemporaryFile(dir=logs, prefix=op+"-", delete=False) as file:
            path = Path(file.name)
        subprocess.run(["open", "-n", "-g", "--stdout", str(path), "--stderr", str(path)+".err",
                        str(APP), "--args", op, str(pid)], check=True)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            text = path.read_text()
            if "DONE" in text or "STOP" in text:
                break
            time.sleep(0.05)
        print(op, text.strip(), flush=True)
        require(f"TestPID={pid} fullScreen=true" in text, "Postman is not in full screen")
        require(f"DONE active=true panels={str(panels).lower()}" in text, "Unexpected focus or overlay state")
        return text

    def measure(name):
        text = subprocess.check_output([str(border)], text=True)
        (logs / (name + ".log")).write_text(text)
        print(name, text.strip(), flush=True)
        require(text.count("border in points") == 1, "Expected exactly one selection")
        match = re.search(r"side coverage ([\d.]+)", text)
        require(match and float(match[1]) > 0.9, "Incomplete border")
        return rectangle(text, "border in points ")

    window = rectangle(send(display, False), "bounds=")
    send("prepare-space", False)
    position = send("point-forward", False)
    x, y = map(float, position.split("Endpoints ")[1].split()[:2])
    try:
        send("start-forward", True)
        first = measure("element")
        left, top, width, height = first
        require(left <= x < left + width and top <= y < top + height and
                0 < width < window[2] and 0 < height < window[3], "No element under pointer")
        for stage, expected in [("whole-window", window), ("element-again", first)]:
            delivery = send("space", True)
            require("Postman Space down=0 up=0" in delivery and
                    "ElementShot Space down=1 up=1" in delivery and
                    "Filter empty=true" in delivery, "Space reached the wrong destination")
            require(measure(stage) == expected, f"Incorrect border at {stage}, expected {expected}")
    finally:
        send("cancel", False)
    send("prepare-space", False)
    control = send("control-space", False)
    require("Postman Space down=1 up=1" in control and "ElementShot Space down=0 up=0" in control and
            "singleSpace=true" in control and "Filter restored=true" in control, "Control input failed")
    print("PASS", display, first, "->", window, "->", first, "no Space passthrough")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("display", choices=["primary", "secondary"])
    parser.add_argument("pid", type=int)
    args = parser.parse_args()
    base = ROOT / ".build/space"
    base.mkdir(exist_ok=True, parents=True)
    check(args.display, args.pid, Path(tempfile.mkdtemp(dir=base)))

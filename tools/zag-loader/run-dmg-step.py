"""Run a packaging subprocess with a hard deadline, without requiring GNU timeout."""
import subprocess
import sys

def main():
    seconds = int(sys.argv[1])
    command = sys.argv[2:]
    if not command or not 1 <= seconds <= 300:
        raise SystemExit("Expected timeout seconds and command")
    try:
        return subprocess.run(command, timeout=seconds).returncode
    except subprocess.TimeoutExpired:
        print(f"FAIL: {command[0]} timed out after {seconds}s", file=sys.stderr, flush=True)
        return 124

if __name__ == "__main__":
    raise SystemExit(main())

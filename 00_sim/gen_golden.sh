#!/bin/bash

# ==============================================================================
# Script Name: gen_golden.sh
# Usage: ./gen_golden.sh [generate_golden.py options]
# Description: Generate and verify golden test vectors into 00_sim/golden_data.
#              Needs only python3 (3.6+, standard library). Runs from any directory.
# ==============================================================================

# ================User Manual===============
# ./gen_golden.sh                    -> all cases in test_cases.py
# ./gen_golden.sh --case pdf_std     -> selected cases (repeatable)
# ./gen_golden.sh --check-only       -> run all checks, write nothing
# ./gen_golden.sh --help             -> all options
# PYTHON=python3.9 ./gen_golden.sh -> use another interpreter (default: python3)
# The last line prints "DATA CHECKSUM"; it must match docs/test_vectors.md.

cd "$(dirname "$0")" || exit 1

PYTHON=${PYTHON:-python3}
if ! "$PYTHON" -c "import sys; sys.exit(sys.version_info < (3, 6))" 2>/dev/null; then
    echo "ERROR: $PYTHON (3.6 or newer) is required (set PYTHON=<interpreter> to override)."
    exit 1
fi

"$PYTHON" generate_golden.py "$@"

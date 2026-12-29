#!/bin/bash

set -e
# removed fail fast flag -x
python -m pytest -v -W always --cov PIL --cov Tests --cov-report term Tests

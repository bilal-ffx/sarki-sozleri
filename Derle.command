#!/bin/bash
cd "$(dirname "$0")"
bash build.sh 2>&1 | tee build.log

#!/bin/bash
# Time dashboard refreshes after toggling one checkbox.
# RUNS=9 ./scripts/bench-todo-feed.sh > /tmp/todo-feed.csv
exec "$(dirname "$0")/bench-engine.sh" todo-feed

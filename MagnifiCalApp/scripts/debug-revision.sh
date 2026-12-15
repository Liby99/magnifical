#!/bin/sh
# Run just before signing. Never put a path, user name, branch name or remote URL in the app.
set -eu
[ "$CONFIGURATION" = Debug ] || exit 0
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$resources"
cd "$SRCROOT"
label="Local build"
if revision=$(git rev-parse --short=9 HEAD 2>/dev/null); then
    case "$(git symbolic-ref --short -q HEAD || true)" in
        main|master) source=main ;;
        "") source=Detached ;;
        *) source=Topic ;;
    esac
    label="$source · $revision"
    if [ -n "$(git --no-optional-locks status --porcelain -- . ../MagnifiCalKit/Package.swift ../MagnifiCalKit/Sources)" ]; then
        label="$label · edits"
    fi
fi
stamp="$resources/MagnifiCalBuild.txt"
if ! printf '%s' "$label" | cmp -s - "$stamp"; then
    printf '%s' "$label" > "$stamp"
fi

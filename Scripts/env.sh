set -eu
mkdir -p .build/tmp .build/cache
export TMPDIR="$PWD/.build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/.build/cache"

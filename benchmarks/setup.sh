#!/usr/bin/env bash
set -euo pipefail

BENCH_DIR="${STRATA_BENCH_DIR:-/tmp/strata-bench}"
TOOLS_DIR="$BENCH_DIR/tools"
mkdir -p "$TOOLS_DIR" "$TOOLS_DIR/src" "$TOOLS_DIR/spright" "$TOOLS_DIR/node"

OS="$(uname -s)"
ARCH="$(uname -m)"

echo "Installing benchmark tools into: $TOOLS_DIR ($OS / $ARCH)"

# 1. houmain/spright (C++ v4.0.0)
if [ ! -x "$TOOLS_DIR/spright/spright" ]; then
  echo "==> Installing spright v4.0.0..."
  SPRIGHT_URL=""
  if [ "$OS" = "Darwin" ] && [ "$ARCH" = "arm64" ]; then
    SPRIGHT_URL="https://github.com/houmain/spright/releases/download/4.0.0/spright-4.0.0-Darwin-arm64.zip"
  elif [ "$OS" = "Linux" ] && [ "$ARCH" = "x86_64" ]; then
    SPRIGHT_URL="https://github.com/houmain/spright/releases/download/4.0.0/spright-4.0.0-Linux.zip"
  else
    echo "Unsupported OS/ARCH for spright prebuilt release: $OS/$ARCH" >&2
    exit 1
  fi
  SPRIGHT_ZIP="$TOOLS_DIR/spright-4.0.0.zip"
  curl -fsSL "$SPRIGHT_URL" -o "$SPRIGHT_ZIP"
  unzip -qo "$SPRIGHT_ZIP" -d "$TOOLS_DIR/spright"
  rm -f "$SPRIGHT_ZIP"
  # Flatten if extracted into a nested subdirectory
  if [ ! -x "$TOOLS_DIR/spright/spright" ]; then
    FOUND_SPRIGHT="$(find "$TOOLS_DIR/spright" -maxdepth 3 -type f -name spright | head -n1 || true)"
    if [ -n "$FOUND_SPRIGHT" ]; then
      chmod +x "$FOUND_SPRIGHT"
      ln -sf "$FOUND_SPRIGHT" "$TOOLS_DIR/spright/spright"
    fi
  fi
  chmod +x "$TOOLS_DIR/spright/spright"
else
  echo "==> spright already installed"
fi

# 2. ChevyRay/crunch (C++)
if [ ! -x "$TOOLS_DIR/crunch" ]; then
  echo "==> Building ChevyRay/crunch (C++)..."
  if [ ! -d "$TOOLS_DIR/src/crunch/.git" ]; then
    rm -rf "$TOOLS_DIR/src/crunch"
    git clone --depth 1 https://github.com/ChevyRay/crunch.git "$TOOLS_DIR/src/crunch"
  fi
  clang++ -O3 -std=c++17 "$TOOLS_DIR/src/crunch/crunch"/*.cpp -o "$TOOLS_DIR/crunch"
  chmod +x "$TOOLS_DIR/crunch"
else
  echo "==> crunch already built"
fi

# 3. Hexeption/FastPack (Rust v0.29.8)
if [ ! -x "$TOOLS_DIR/cargo/bin/fastpack" ]; then
  echo "==> Building fastpack (Rust) via cargo install..."
  cargo install fastpack --version 0.29.8 --locked --root "$TOOLS_DIR/cargo"
else
  echo "==> fastpack already installed"
fi

# 4. odrick/free-tex-packer-core (Node.js v0.5.0)
if [ ! -d "$TOOLS_DIR/node/node_modules/free-tex-packer-core" ]; then
  echo "==> Installing free-tex-packer-core@0.5.0 (Node.js)..."
  npm install --no-audit --no-fund --prefix "$TOOLS_DIR/node" free-tex-packer-core@0.5.0
else
  echo "==> free-tex-packer-core already installed"
fi

# 5. wo1fsea/PyTexturePacker (Python v1.2.1)
if [ ! -x "$TOOLS_DIR/venv/bin/python" ] || ! "$TOOLS_DIR/venv/bin/python" -c "import PyTexturePacker, PIL" >/dev/null 2>&1; then
  echo "==> Installing PyTexturePacker==1.2.1 + Pillow (Python)..."
  rm -rf "$TOOLS_DIR/venv"
  if ! (uv venv "$TOOLS_DIR/venv" && uv pip install --python "$TOOLS_DIR/venv/bin/python" PyTexturePacker==1.2.1 Pillow); then
    echo "==> Retrying PyTexturePacker venv with Python 3.13..."
    rm -rf "$TOOLS_DIR/venv"
    uv venv --python 3.13 "$TOOLS_DIR/venv"
    uv pip install --python "$TOOLS_DIR/venv/bin/python" PyTexturePacker==1.2.1 Pillow
  fi
else
  echo "==> PyTexturePacker already installed"
fi

echo "All benchmark tools ready in $TOOLS_DIR"

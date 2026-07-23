#!/usr/bin/env bash
# verify-test-env.sh — Verify isolated Moonstone test environment
#
# Usage (after sourcing setup-test-env.sh):
#   bash scripts/verify-test-env.sh

set -eu

PASS=0
FAIL=0

assert_pass() {
  echo "  ✓ $1"
  PASS=$((PASS + 1))
}

assert_fail() {
  echo "  ✗ $1"
  FAIL=$((FAIL + 1))
}

# ---------------------------------------------------------------------------
# 1. Isolation check
# ---------------------------------------------------------------------------
echo "=== Isolation Check ==="

if [ -z "${TEST_ENV_DIR:-}" ]; then
  echo "Error: TEST_ENV_DIR is not set. Did you source setup-test-env.sh first?"
  exit 1
fi

if [ -z "${MOONSTONE_HOME:-}" ]; then
  echo "Error: MOONSTONE_HOME is not set. Did you source setup-test-env.sh first?"
  exit 1
fi

if echo "$MOONSTONE_HOME" | grep -q "$TEST_ENV_DIR"; then
  assert_pass "MOONSTONE_HOME is under temp dir: $MOONSTONE_HOME"
else
  assert_fail "MOONSTONE_HOME is NOT under temp dir: $MOONSTONE_HOME"
fi

if [ "$MOONSTONE_HOME" = "$HOME/.moonstone" ]; then
  assert_fail "MOONSTONE_HOME equals host home!"
else
  assert_pass "MOONSTONE_HOME does not point to host ~/.moonstone"
fi

# ---------------------------------------------------------------------------
# 2. Resolution check
# ---------------------------------------------------------------------------
echo ""
echo "=== Resolution Check ==="

TEST_PROJECT="${TEST_ENV_DIR}/test-project"
rm -rf "$TEST_PROJECT"
mkdir -p "$TEST_PROJECT"

cd "$TEST_PROJECT"
moon init . --name test-app --no-sync
assert_pass "moon init succeeded"

# Add local registry to project moonstone.toml so packages resolve.
# NOTE: [[registries]] array syntax is now canonical.
cat >>"$TEST_PROJECT/moonstone.toml" <<'EOF'

[[registries]]
name = "test-local"
url = "file://${TEST_REGISTRY_PATH}"
priority = 0
EOF

# Switch runtime to testing/lua so resolution works
moon interpreter set testing/lua@5.4.7 --no-sync
assert_pass "moon interpreter set testing/lua@5.4.7 succeeded"

moon add testing/lua@5.4.7
assert_pass "moon add testing/lua@5.4.7 succeeded"

moon add testing/ballad
assert_pass "moon add testing/ballad succeeded"

moon sync
assert_pass "moon sync succeeded"

if [ -d "$TEST_PROJECT/.moonstone/env" ]; then
  assert_pass ".moonstone/env/ directory exists"
else
  assert_fail ".moonstone/env/ directory missing"
fi

# Check that resolved packages appear in moon list
LIST_OUTPUT="$(moon list 2>/dev/null || true)"
if echo "$LIST_OUTPUT" | grep -q "testing/lua"; then
  assert_pass "moon list shows testing/lua"
else
  assert_fail "moon list missing testing/lua"
fi

if echo "$LIST_OUTPUT" | grep -q "testing/ballad"; then
  assert_pass "moon list shows testing/ballad"
else
  assert_fail "moon list missing testing/ballad"
fi

# Verify moon env works inside the project
ENV_OUTPUT="$(moon env 2>/dev/null || true)"
if echo "$ENV_OUTPUT" | grep -q "Moonstone Environment"; then
  assert_pass "moon env works inside project"
else
  assert_fail "moon env failed inside project"
fi

# ---------------------------------------------------------------------------
# 3. Host preservation check
# ---------------------------------------------------------------------------
echo ""
echo "=== Host Preservation Check ==="

if [ -d "$HOME/.moonstone" ]; then
  assert_pass "Host ~/.moonstone still exists (not deleted)"
else
  assert_fail "Host ~/.moonstone missing"
fi

# Verify moon binary still works
if command -v moon >/dev/null 2>&1; then
  assert_pass "moon binary is available in PATH"
else
  assert_fail "moon binary not found in PATH"
fi

# ---------------------------------------------------------------------------
# 4. Summary
# ---------------------------------------------------------------------------
echo ""
echo "==================================="
echo "  Passed: $PASS"
echo "  Failed: $FAIL"
echo "==================================="

if [ "$FAIL" -gt 0 ]; then
  echo ""
  echo "Some checks failed. Inspect ${TEST_PROJECT} for details."
  exit 1
fi

echo ""
echo "All checks passed! Clean up with:"
echo "  rm -rf \"${TEST_ENV_DIR}\""

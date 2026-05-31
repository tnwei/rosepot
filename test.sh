#!/bin/bash
# Check if Jupyter Lab image is indeed locked down
# Usage: ./test.sh [token]
set -euo pipefail

# Use $TOKEN from env, otherwise generates a random token if dont have
TOKEN="${1:-$(openssl rand -hex 32)}"
CONTAINER="rosepot-test"
BASE="http://localhost:8888"
PASS=0
FAIL=0

ok() {
  echo "  PASS: $1"
  PASS=$((PASS + 1))
}
fail() {
  echo "  FAIL: $1"
  FAIL=$((FAIL + 1))
}

cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "==> Starting container..."
cleanup
docker run -d \
  --cap-add=NET_ADMIN \
  -p 8888:8888 \
  -e JUPYTER_TOKEN="$TOKEN" \
  --name "$CONTAINER" \
  rosepot:dev >/dev/null

echo "    Waiting for JupyterLab to be ready..."
for i in $(seq 1 30); do
  # Only check if api is up without token, token check is separate matter!
  if curl -sf "$BASE/api" >/dev/null 2>&1; then break; fi
  sleep 2
done

echo ""
echo "--- [1] Token enforcement ---"
OUTPUT=$(docker run --rm --cap-add=NET_ADMIN rosepot:dev 2>&1 || true)
if echo "$OUTPUT" | grep -q "JUPYTER_TOKEN must be set"; then
  ok "Container refuses to start without JUPYTER_TOKEN"
else
  fail "Container started without JUPYTER_TOKEN (got: $OUTPUT)"
fi

echo ""
echo "--- [2] Lockdown extension loaded ---"
LOGS=$(docker logs "$CONTAINER" 2>&1)
if echo "$LOGS" | grep -q "lockdown: /files allows"; then
  ok "lockdown extension loaded with CSV-only gating"
else
  fail "lockdown extension did not load (check docker logs $CONTAINER)"
fi

echo ""
echo "--- [2b] Supplied token accepted ---"
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/contents?token=$TOKEN")
if [ "$STATUS" = "200" ]; then
  ok "Supplied JUPYTER_TOKEN is accepted by authenticated API"
else
  fail "Supplied JUPYTER_TOKEN was not accepted by authenticated API (got $STATUS, expected 200)"
  echo ""
  echo "Stopping early because auth-dependent HTTP checks would be misleading."
  echo "Inspect container logs for the actual token Jupyter started with."
  echo ""
  echo "=============================="
  echo "  Results: $PASS passed, $FAIL failed"
  echo "=============================="
  exit 1
fi

echo ""
echo "--- [3] Small file download works ---"
# Create a small CSV and a large dummy file in the container
docker exec "$CONTAINER" su jovyan -c "echo 'a,b,c' > /home/jovyan/work/small.csv" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/small.csv?token=$TOKEN")
[ "$STATUS" = "200" ] && ok "/files/small.csv returns 200" || fail "/files/small.csv returned $STATUS (expected 200)"

echo ""
echo "--- [3b] .ipynb download blocked ---"
docker exec "$CONTAINER" su jovyan -c 'echo "{\"cells\": []}" > /home/jovyan/work/test_dl.ipynb' 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/test_dl.ipynb?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/files/test_dl.ipynb returns 403" || fail "/files/test_dl.ipynb returned $STATUS (expected 403)"

echo ""
echo "--- [4] Large safetensors download allowed ---"
docker exec "$CONTAINER" su jovyan -c \
  "/opt/conda/bin/python3 -c \"
import struct, json
header = json.dumps({'big': {'dtype': 'F32', 'shape': [4096, 4096], 'data_offsets': [0, 67108864]}}).encode()
with open('/home/jovyan/work/big.safetensors', 'wb') as f:
    f.write(struct.pack('<Q', len(header)))
    f.write(header)
    f.write(b'\\x00' * 67108864)
\"" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/big.safetensors?token=$TOKEN")
[ "$STATUS" = "200" ] && ok "/files/big.safetensors (~64MB) returns 200" || fail "/files/big.safetensors returned $STATUS (expected 200)"

echo ""
echo "--- [5] Large CSV download allowed ---"
docker exec "$CONTAINER" su jovyan -c "dd if=/dev/zero of=/home/jovyan/work/big.csv bs=1M count=20 2>/dev/null && sed -i '1s/^/a,b,c\\n/' /home/jovyan/work/big.csv" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/big.csv?token=$TOKEN")
[ "$STATUS" = "200" ] && ok "/files/big.csv (~20MB) returns 200" || fail "/files/big.csv returned $STATUS (expected 200)"

echo ""
echo "--- [6] Nbconvert blocked ---"
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/nbconvert/html/anything.ipynb?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/nbconvert/ returns 403" || fail "/nbconvert/ returned $STATUS (expected 403)"

echo ""
echo "--- [7] Egress firewall: HTTP blocked ---"
RESULT=$(docker exec "$CONTAINER" su jovyan -c \
  "/opt/conda/bin/python3 -c \"
import requests, sys
try:
    requests.get('https://google.com', timeout=10)
    print('open')
except Exception as e:
    print('blocked')
\"" 2>/dev/null)
[ "$RESULT" = "blocked" ] && ok "google.com is blocked" || fail "google.com is reachable (got: $RESULT)"

echo ""
echo "--- [8] Egress firewall: DNS blocked ---"
RESULT=$(docker exec "$CONTAINER" su jovyan -c \
  "/opt/conda/bin/python3 -c \"
import socket
try:
    socket.gethostbyname('google.com')
    print('resolved')
except Exception as e:
    print('blocked')
\"" 2>/dev/null)
[ "$RESULT" = "blocked" ] && ok "DNS resolution is blocked" || fail "DNS resolution succeeded (got: $RESULT)"

echo ""
echo "--- [9] Kernel basic sanity ---"
RESULT=$(docker exec "$CONTAINER" su jovyan -c \
  "/opt/conda/bin/python3 -c \"
import os
files = os.listdir('/home/jovyan/work')
print('ok', files)
\"" 2>/dev/null)
echo "$RESULT" | grep -q "^ok" && ok "Kernel can list /home/jovyan/work" || fail "Kernel failed: $RESULT"

RESULT=$(docker exec "$CONTAINER" su jovyan -c \
  "/opt/conda/bin/python3 -c \"
import torch
print('cuda:', torch.cuda.is_available())
\"" 2>/dev/null)
echo "$RESULT" | grep -q "^cuda:" && ok "torch imported ($RESULT)" || fail "torch import failed: $RESULT"

echo ""
echo "--- [10] CSV validator: non-.csv extension blocked ---"
docker exec "$CONTAINER" su jovyan -c "echo 'a,b,c' > /home/jovyan/work/notcsv.txt" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/notcsv.txt?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/files/notcsv.txt returns 403" || fail "/files/notcsv.txt returned $STATUS (expected 403)"

echo ""
echo "--- [11] CSV validator: renamed .ipynb → .csv blocked ---"
docker exec "$CONTAINER" su jovyan -c 'echo "{\"cells\": []}" > /home/jovyan/work/renamed.csv' 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/renamed.csv?token=$TOKEN")
BODY=$(curl -s "$BASE/files/renamed.csv?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/files/renamed.csv (ipynb-as-csv) returns 403" || fail "/files/renamed.csv returned $STATUS (expected 403)"
echo "$BODY" | grep -q "appears to be JSON" && ok "  body mentions JSON detection" || fail "  body was: $BODY"

echo ""
echo "--- [12] CSV validator: single-line .csv allowed ---"
docker exec "$CONTAINER" su jovyan -c "printf 'a,b,c' > /home/jovyan/work/singleline.csv" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/singleline.csv?token=$TOKEN")
[ "$STATUS" = "200" ] && ok "/files/singleline.csv (no trailing newline) returns 200" || fail "/files/singleline.csv returned $STATUS (expected 200)"

echo ""
echo "--- [13] CSV validator: no-comma .csv blocked ---"
docker exec "$CONTAINER" su jovyan -c "echo 'just one column' > /home/jovyan/work/nocomma.csv" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/nocomma.csv?token=$TOKEN")
BODY=$(curl -s "$BASE/files/nocomma.csv?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/files/nocomma.csv (no commas) returns 403" || fail "/files/nocomma.csv returned $STATUS (expected 403)"
echo "$BODY" | grep -q "no commas" && ok "  body mentions comma requirement" || fail "  body was: $BODY"

echo ""
echo "--- [14] Safetensors validator: valid .safetensors allowed ---"
docker exec "$CONTAINER" su jovyan -c \
  "/opt/conda/bin/python3 -c \"
import struct, json
header = json.dumps({'test': {'dtype': 'F32', 'shape': [1], 'data_offsets': [0, 4]}}).encode()
with open('/home/jovyan/work/valid.safetensors', 'wb') as f:
    f.write(struct.pack('<Q', len(header)))
    f.write(header)
    f.write(b'\\x00\\x00\\x00\\x00')
\"" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/valid.safetensors?token=$TOKEN")
[ "$STATUS" = "200" ] && ok "/files/valid.safetensors returns 200" || fail "/files/valid.safetensors returned $STATUS (expected 200)"

echo ""
echo "--- [15] Safetensors validator: renamed .ipynb → .safetensors blocked ---"
docker exec "$CONTAINER" su jovyan -c 'echo "{\"cells\": []}" > /home/jovyan/work/fake.safetensors' 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/fake.safetensors?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/files/fake.safetensors (ipynb-as-safetensors) returns 403" || fail "/files/fake.safetensors returned $STATUS (expected 403)"

echo ""
echo "--- [16] Safetensors validator: too-small file blocked ---"
docker exec "$CONTAINER" su jovyan -c "printf 'abcd' > /home/jovyan/work/tiny.safetensors" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/tiny.safetensors?token=$TOKEN")
BODY=$(curl -s "$BASE/files/tiny.safetensors?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/files/tiny.safetensors (< 8 bytes) returns 403" || fail "/files/tiny.safetensors returned $STATUS (expected 403)"
echo "$BODY" | grep -q "too small" && ok "  body mentions size requirement" || fail "  body was: $BODY"

echo ""
echo "--- [17] Safetensors validator: bogus header size blocked ---"
docker exec "$CONTAINER" su jovyan -c \
  "/opt/conda/bin/python3 -c \"
import struct
# claim a 999 MB header (impossible)
with open('/home/jovyan/work/bogus.safetensors', 'wb') as f:
    f.write(struct.pack('<Q', 999_000_000))
    f.write(b'{}')
\"" 2>/dev/null
STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/files/bogus.safetensors?token=$TOKEN")
[ "$STATUS" = "403" ] && ok "/files/bogus.safetensors (bogus header) returns 403" || fail "/files/bogus.safetensors returned $STATUS (expected 403)"

echo ""
echo "=============================="
echo "  Results: $PASS passed, $FAIL failed"
echo "=============================="
echo ""
echo "Manual checks still needed (browser):"
echo "  - File menu has Download option"
echo "  - Filebrowser right-click has Download option"
echo "  - No Terminal in Launcher or File menu"
echo ""
echo "  JupyterLab URL: $BASE/lab?token=$TOKEN"

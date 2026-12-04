#!/usr/bin/env bash
# Create deterministic fixture files and start the test servers.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p "fixtures/Movies/Alien (1979)" "fixtures/Shows/Firefly/Season 1"
python3 - <<'PY'
import random, os
def blob(path, size, seed):
    r = random.Random(seed)
    with open(path, "wb") as f:
        f.write(bytes(r.getrandbits(8) for _ in range(size)))
blob("fixtures/Movies/Alien (1979)/Alien.1979.1080p.mkv", 3 * 1024 * 1024 + 123, 1)
blob("fixtures/Movies/Alien (1979)/Alien.1979.1080p.en.srt", 2048, 2)
blob("fixtures/Shows/Firefly/Season 1/Firefly.S01E01.mkv", 512 * 1024, 3)
blob("fixtures/Shows/Firefly/Season 1/Firefly.S01E02.mkv", 700 * 1024 + 7, 4)
open("fixtures/notes.txt", "w").write("not a video\n")
PY
# SFTP key login: two throwaway Ed25519 keys (one with the passphrase "coyotl-key"), made
# fresh on each machine and never committed.
mkdir -p keys
[ -f keys/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -C coyotl-test -f keys/id_ed25519
[ -f keys/id_ed25519_pass ] || ssh-keygen -q -t ed25519 -N 'coyotl-key' -C coyotl-test-pass -f keys/id_ed25519_pass
# Issue #200: an RSA key; a user CA that signs certificates for the user coyotl: for the
# Ed25519 key (next to it, so it is found), for the RSA key, and an expired one for a key of its
# own.
[ -f keys/id_rsa ] || ssh-keygen -q -t rsa -b 3072 -N '' -C coyotl-test-rsa -f keys/id_rsa
cp keys/id_rsa.pub keys/authorized_keys_rsa
if [ ! -f keys/user_ca ]; then
  ssh-keygen -q -t ed25519 -N '' -C coyotl-user-ca -f keys/user_ca
  ssh-keygen -q -t ed25519 -N '' -C coyotl-test-old -f keys/id_ed25519_old
  ssh-keygen -q -s keys/user_ca -I coyotl-test -n coyotl -V -1d:+520w keys/id_ed25519.pub
  ssh-keygen -q -s keys/user_ca -I coyotl-test-rsa -n coyotl -V -1d:+520w keys/id_rsa.pub
  ssh-keygen -q -s keys/user_ca -I coyotl-test-old -n coyotl -V 20200101:20200102 keys/id_ed25519_old.pub
fi
cat keys/id_ed25519.pub keys/id_ed25519_pass.pub keys/id_rsa.pub > keys/authorized_keys
# Issue #197: throwaway TLS certificates for FTPS and WebDAV over HTTPS, made fresh on each
# machine and never committed: a self-signed one, another self-signed one (a "changed"
# certificate), and a test CA with a server certificate it signed.
mkdir -p certs
if [ ! -f certs/self.pem ]; then
  ip=172.29.0.12
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=coyotl-test/O=Coyotl Test" \
    -addext "subjectAltName=IP:$ip" -keyout certs/self.key -out certs/self.pem 2>/dev/null
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=coyotl-other" \
    -addext "subjectAltName=IP:$ip" -keyout certs/other.key -out certs/other.pem 2>/dev/null
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Coyotl Test CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -keyout certs/ca.key -out certs/ca.pem 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -subj "/CN=$ip" -keyout certs/server-ca.key -out certs/server-ca.csr 2>/dev/null
  printf "subjectAltName=IP:%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n" "$ip" > certs/server-ca.ext
  openssl x509 -req -in certs/server-ca.csr -CA certs/ca.pem -CAkey certs/ca.key -CAcreateserial \
    -days 3650 -extfile certs/server-ca.ext -out certs/server-ca.pem 2>/dev/null
  chmod 0644 certs/*.key
fi
# Issue #198: client certificates for mutual TLS, signed by a client test CA: the certificate
# with its key in a file of its own, both in one file, the key encrypted (PKCS#8) and as PKCS#12
# (also the older 3DES format), all with the passphrase "coyotl-cert"; and a self-signed one the
# servers do not accept.
if [ ! -f certs/client.pem ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Coyotl Client CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -keyout certs/client-ca.key -out certs/client-ca.pem 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -subj "/CN=coyotl-client/O=Coyotl Test" \
    -keyout certs/client.key -out certs/client.csr 2>/dev/null
  printf "basicConstraints=CA:FALSE\nextendedKeyUsage=clientAuth\n" > certs/client.ext
  openssl x509 -req -in certs/client.csr -CA certs/client-ca.pem -CAkey certs/client-ca.key \
    -CAcreateserial -days 3650 -extfile certs/client.ext -out certs/client.pem 2>/dev/null
  cat certs/client.pem certs/client.key > certs/client-both.pem
  openssl pkcs8 -topk8 -in certs/client.key -passout pass:coyotl-cert -out certs/client-enc.key
  openssl pkcs12 -export -in certs/client.pem -inkey certs/client.key -passout pass:coyotl-cert \
    -out certs/client.p12
  openssl pkcs12 -export -legacy -in certs/client.pem -inkey certs/client.key \
    -passout pass:coyotl-cert -out certs/client-legacy.p12 2>/dev/null || true
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=coyotl-stranger" \
    -keyout certs/stranger.key -out certs/stranger.pem 2>/dev/null
  chmod 0644 certs/*.key certs/*.p12
fi
# Issue #151: the writable share; each test works in a folder of its own.
mkdir -p writable && chmod 0777 writable
docker compose up -d --build --wait 2>/dev/null || docker compose up -d --build
# Wait until every service accepts connections (CI starts the tests right after this).
for hp in 172.29.0.10:445 172.29.0.11:2049 172.29.0.12:8080 172.29.0.12:21 172.29.0.12:2022 172.29.0.12:8081 172.29.0.12:2023 172.29.0.12:2024 172.29.0.12:2025 172.29.0.12:2121 172.29.0.12:2190 172.29.0.12:990 172.29.0.12:2191 172.29.0.12:2192 172.29.0.12:8443 172.29.0.12:2193 172.29.0.12:8444 172.29.0.12:8082 172.29.0.12:9002 172.29.0.13:9000 172.29.0.13:9001 172.29.0.13:9443; do
  for _ in $(seq 60); do
    (exec 3<>"/dev/tcp/${hp%:*}/${hp#*:}") 2>/dev/null && break
    sleep 1
  done
done
echo "test servers: smb://172.29.0.10/media nfs://172.29.0.11/media webdav http://172.29.0.12:8080 sftp :2022 (OpenSSH certificates :2024, RSA :2025) ftp :21, ftps :2190 (implicit :990, CA :2191), webdav https :8443, mutual TLS ftps :2193 webdav :8444, webdav token :8082, s3 http://172.29.0.13:9000 (writable :9001, https :9443, read-only key 172.29.0.12:9002)"

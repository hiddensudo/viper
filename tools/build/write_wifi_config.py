import hashlib
import re
import sys
from pathlib import Path

ssid, password, _ = sys.stdin.buffer.read().split(b"\0")
if not 1 <= len(ssid) <= 32:
    sys.exit("The Wi-Fi SSID must be 1 to 32 bytes.")
if re.fullmatch(rb"[0-9a-fA-F]{64}", password):
    psk = password.decode("ascii").lower()
elif 8 <= len(password) <= 63 and all(32 <= char <= 126 for char in password):
    psk = hashlib.pbkdf2_hmac("sha1", password, ssid, 4096, 32).hex()
else:
    sys.exit("Use an 8 to 63 character WPA passphrase or a 64-digit hexadecimal PSK.")

template = Path(sys.argv[1]).read_text().rstrip()
Path(sys.argv[2]).write_text(
    f"{template}\n\nnetwork={{\n    ssid={ssid.hex()}\n    psk={psk}\n}}\n"
)

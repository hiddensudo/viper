import re
import sys
from pathlib import Path

user_hash, root_hash = sys.stdin.read().splitlines()
username = sys.argv[1]
source, target, config = map(Path, sys.argv[2:])
users, matches = re.subn(
    r"^hidden(\s+\S+)\s+hidden(\s+\S+)\s+\*\s+/home/hidden(?=\s)",
    lambda match: f"{username}{match[1]} {username}{match[2]} {user_hash} /home/{username}",
    source.read_text(), flags=re.MULTILINE
)
if matches != 1:
    sys.exit("Expected one locked hidden user in the users table.")
target.write_text(users)

settings = config.read_text()
settings, matches = re.subn(
    r"^# BR2_TARGET_ENABLE_ROOT_LOGIN is not set$",
    lambda _: "BR2_TARGET_ENABLE_ROOT_LOGIN=y\n"
              + "BR2_TARGET_GENERIC_ROOT_PASSWD=\"" + root_hash.replace("$", "$$") + "\"",
    settings, flags=re.MULTILINE
)
if matches != 1:
    sys.exit("Expected password login for root to be disabled in the base config.")
config.write_text(settings)

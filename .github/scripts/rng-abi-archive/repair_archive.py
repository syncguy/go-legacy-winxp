"""Repair the single missing SDK runtime metadata file; preserve every existing file."""
import hashlib
import json
import pathlib
import shutil
import sys
import zipfile

old, new, env, report = map(pathlib.Path, sys.argv[1:])
expected = "5e68e634fda5ea14cb32d76c1e1f436cdc544af803259b054b31ec4d30271d23"
def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()
def manifest(path):
    result = {}
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None, "ZIP CRC failure"
        for entry in z.infolist():
            name = entry.filename.replace("\\", "/")
            assert name not in result, f"Duplicate ZIP entry {name}"
            with z.open(entry) as f:
                result[name] = (entry.file_size, hashlib.file_digest(f, "sha256").hexdigest())
    return result
assert sha(old) == expected, "Incorrect original SDK"
data = env.read_bytes()
assert hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest() == "6ff2b921d464bc64266c9d84a67a33fb5505d216", "Incorrect root go.env blob"
original = manifest(old)
entry = "go-legacy-win7/go.env"
assert entry not in original
shutil.copyfile(old, new)
with zipfile.ZipFile(new, "a", compression=zipfile.ZIP_DEFLATED) as z:
    z.write(env, entry)
actual = manifest(new)
assert set(actual) == set(original) | {entry}
assert all(actual[k] == v for k, v in original.items()), "Existing SDK entry changed"
assert actual[entry] == (len(data), hashlib.sha256(data).hexdigest())
result = dict(status="NOT_QUALIFIED", original=sha(old), repaired=sha(new), unchanged_entries=len(original), new_entry=entry, go_env_sha256=actual[entry][1], crc="PASS", source_build="047f46270eae4fcb27368ec9e45466c5f1045910", source_tree="13d8d9905acc485962964bbc2d66b11a50f8d017", source_artifact=18169032690)
report.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
print(json.dumps(result))

"""TAK Easy Server: read and change OpenTAKServer's config.yml.

Runs with OpenTAKServer's Python (it ships PyYAML).

    tes_config.py CONFIG set KEY=VALUE [KEY=VALUE ...]
        VALUE is read as YAML, so true, 12 and "text" keep their types.
    tes_config.py CONFIG set-if-default KEY DEFAULT NEW
        Change KEY to NEW only while it still holds DEFAULT.
    tes_config.py CONFIG copy-from OTHER_CONFIG KEY [KEY ...]
        Copy the named keys from another config.yml (used by restore).
    tes_config.py CONFIG get KEY
"""

import os
import sys
import tempfile

import yaml


def load(path):
    with open(path, "r", encoding="utf-8") as handle:
        return yaml.safe_load(handle) or {}


def save(path, data):
    folder = os.path.dirname(os.path.abspath(path))
    mode = os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o600
    fd, temp = tempfile.mkstemp(dir=folder, prefix=".config-", suffix=".yml")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(yaml.safe_dump(data))
        os.chmod(temp, mode)
        os.replace(temp, path)
    except BaseException:
        if os.path.exists(temp):
            os.unlink(temp)
        raise


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    path, command, rest = argv[1], argv[2], argv[3:]
    data = load(path)

    if command == "set":
        for item in rest:
            key, _, value = item.partition("=")
            data[key] = yaml.safe_load(value) if value != "" else ""
        save(path, data)
    elif command == "set-if-default":
        key, default, new = rest
        if str(data.get(key)) == default:
            data[key] = new
            save(path, data)
            print("changed")
        else:
            print("kept")
    elif command == "copy-from":
        other = load(rest[0])
        for key in rest[1:]:
            if key in other:
                data[key] = other[key]
        save(path, data)
    elif command == "get":
        value = data.get(rest[0])
        print("" if value is None else value)
    else:
        sys.exit(f"Unknown command: {command}")


if __name__ == "__main__":
    main(sys.argv)

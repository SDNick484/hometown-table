"""What ha-deploy's release mode reads from this repo, checked offline: deploy/app.toml (the manifest), deploy/build.sh
(one release) and deploy/hometown.initd, and that they stay in step with the installer. The real adopt, deploy and
rollback run in deploy/rehearse.sh (CI's `release` job), which also runs the deployer's own `manifest-check`."""
import base64
import io
import os
import re
import shutil
import subprocess
import tarfile
import tomllib

import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# What the installer's payload holds besides a release: its own parts.
INSTALLER_ONLY = ("ops/", "installer/", "deploy/", "COMMIT")


def read(*parts):
    with open(os.path.join(ROOT, *parts), encoding="utf-8") as f:
        return f.read()


MANIFEST = tomllib.loads(read("deploy", "app.toml"))


def files_in(top):
    return {os.path.relpath(os.path.join(d, f), top): os.path.join(d, f) for d, _, names in os.walk(top) for f in names}


def build_release(repo, out):
    out.mkdir()
    env = {"PATH": os.environ["PATH"], "HOME": str(out.parent), "HADEPLOY_OUT": str(out), "HADEPLOY_SHA": "0" * 40}
    subprocess.run(["sh", "deploy/build.sh"], cwd=repo, check=True, env=env)
    return files_in(out)


def build_payload(repo, env=None):
    r = subprocess.run(["sh", "installer/build.sh"], cwd=repo, capture_output=True, text=True, env=env)
    assert r.returncode == 0, r.stderr
    with open(os.path.join(repo, "dist", "setup-hometown.sh"), encoding="utf-8") as f:
        payload = f.read().split("\n__PAYLOAD_BELOW__\n", 1)[1]
    with tarfile.open(fileobj=io.BytesIO(base64.b64decode(payload)), mode="r:gz") as tar:
        return {m.name.removeprefix("hometown/"): tar.extractfile(m).read() for m in tar.getmembers() if m.isfile()}


@pytest.fixture
def checkout(tmp_path):
    """A copy of what the two builds read, to add files to."""
    repo = tmp_path / "repo"
    keep = ("routes", "commands", "static", "ops", "installer", "deploy", "requirements-mcp.txt", ".gitignore")
    for name in [n for n in os.listdir(ROOT) if n.endswith(".py") or n in keep]:
        src, dst = os.path.join(ROOT, name), repo / name
        repo.mkdir(exist_ok=True)
        shutil.copytree(src, dst) if os.path.isdir(src) else shutil.copy2(src, dst)
    return repo


# ---------------------------------------------------------------- the manifest
def test_manifest_meets_the_contract():
    known = {"schema", "service_user", "services", "init_scripts", "apk_packages", "data_dirs", "snapshot_exclude", "build",
             "migrate", "cron", "health_timeout_s", "ignore_paths"}
    assert set(MANIFEST) <= known, "the deployer refuses a manifest with an unknown key"
    assert type(MANIFEST["schema"]) is int and MANIFEST["schema"] == 1
    assert MANIFEST["service_user"] == "hometown"
    assert MANIFEST["services"] == ["hometown"]            # hometown-mcp runs as another user: the installer keeps it
    assert MANIFEST["init_scripts"] == {"hometown": "deploy/hometown.initd"}
    assert MANIFEST["data_dirs"] == ["/var/lib/hometown"]
    assert MANIFEST["build"] == ["sh", "deploy/build.sh"]
    assert type(MANIFEST["health_timeout_s"]) is int and 5 <= MANIFEST["health_timeout_s"] <= 600
    assert "cron" not in MANIFEST                          # every job needs root: it reads the root-only config
    assert "migrate" not in MANIFEST                       # app.init_db migrates at start
    for path in ("deploy/hometown.initd", "deploy/build.sh"):
        assert os.path.isfile(os.path.join(ROOT, path)), path


def test_manifest_packages_are_the_installers():
    installed = re.search(r"^apk add --no-cache ([^>]+?) >", read("installer", "setup-head.sh"), re.M).group(1).split()
    assert MANIFEST["apk_packages"] == [p for p in installed if p != "py3-virtualenv"]   # that one is for the MCP's venv


def test_ignored_paths_exist_and_are_not_shipped(tmp_path):
    shipped = {name.split("/")[0] for name in build_release(ROOT, tmp_path / "out")}
    for path in MANIFEST["ignore_paths"]:
        assert os.path.normpath(path) == path and not path.startswith(("/", "..")), path
        assert os.path.exists(os.path.join(ROOT, path)), path
        assert path.split("/")[0] not in shipped, path
        assert path not in ("deploy", "deploy/app.toml", "deploy/build.sh", "deploy/hometown.initd"), path


# ---------------------------------------------------------------- the build
def test_a_new_file_reaches_both_install_paths(checkout, tmp_path):
    """installer/build.sh takes the app from deploy/build.sh, so there is one list of what ships."""
    new = ("newmodule.py", "routes/newroute.py", "commands/newchore.py", "static/js/newscreen.js")
    for name in new:
        (checkout / name).write_text("")
    (checkout / "routes" / "__pycache__").mkdir(exist_ok=True)
    (checkout / "routes" / "__pycache__" / "x.pyc").write_text("")
    release = build_release(checkout, tmp_path / "out")
    payload = build_payload(checkout)
    assert set(new) | {"app.py", "manage.py", "mcp_http.py", "mcp_server.py", "mcp_remote.py", "requirements-mcp.txt"} <= set(release)
    assert {n for n in payload if not n.startswith(INSTALLER_ONLY)} == set(release)
    for name, path in release.items():
        with open(path, "rb") as f:
            assert payload[name] == f.read(), name
    assert not [n for n in release if "__pycache__" in n]


def test_release_leaves_the_deployers_files_alone_and_has_no_links(tmp_path):
    out = tmp_path / "out"
    release = build_release(ROOT, out)
    assert "COMMIT" not in release and not (out / ".ha-deploy").exists() and not (out / "venv").exists()
    assert not [p for p in out.rglob("*") if p.is_symlink()]


def test_build_needs_an_output_directory(tmp_path):
    env = {"PATH": os.environ["PATH"], "HOME": str(tmp_path)}
    r = subprocess.run(["sh", "deploy/build.sh"], cwd=ROOT, capture_output=True, text=True, env=env)
    assert r.returncode != 0 and "HADEPLOY_OUT" in r.stderr


@pytest.mark.parametrize("origin", ["https://github.com/example/hometown-table", "https://github.com/example/hometown-table.git",
                                    "git@" + "github.com:example/hometown-table.git"])
def test_installer_writes_commit_only_for_a_clean_checkout(checkout, origin):
    # the developer's own git config (hooks, signing) stays out of this throwaway repository
    env = {**os.environ, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CEILING_DIRECTORIES": str(checkout.parent)}

    def git(*args):
        who = ("-c", "user.name=Alex", "-c", "user.email=alex@example.com")
        return subprocess.run(["git", *who, *args], cwd=checkout, env=env, check=True, capture_output=True, text=True).stdout.strip()

    assert "COMMIT" not in build_payload(checkout, env)     # not a git checkout
    git("init", "-q")
    git("remote", "add", "origin", origin)
    git("add", "-A")
    git("commit", "-q", "-m", "x")
    assert build_payload(checkout, env)["COMMIT"].decode() == f"{git('rev-parse', 'HEAD')}\nexample/hometown-table\n"
    (checkout / "stray.py").write_text("")                  # would ship, and is not in the commit
    assert "COMMIT" not in build_payload(checkout, env)


# ---------------------------------------------------------------- both layouts
@pytest.mark.parametrize("script, var", [("deploy/hometown.initd", "command_args"), ("installer/init-hometown-mcp", "directory"),
                                         ("installer/init-hometown-mcp", "command_args")])
def test_init_scripts_run_current_when_there_is_one(tmp_path, script, var):
    app = tmp_path / "hometown"
    (app / "releases" / "a").mkdir(parents=True)
    text = re.sub(r"/opt/hometown(?!-mcp)", str(app), read(*script.split("/"))).replace("/etc/conf.d/hometown", str(tmp_path / "none"))
    assert "/etc/conf.d/hometown" not in text

    def value():
        return subprocess.run(["sh", "-c", f'{text}\necho "${var}"'], capture_output=True, text=True, check=True).stdout

    assert str(app) in value() and f"{app}/current" not in value()
    (app / "current").symlink_to("releases/a")
    assert f"{app}/current" in value()


@pytest.mark.parametrize("job, command", [("scan", "scan"), ("sync", "sync-visits"), ("tidy", "tidy")])
def test_cron_jobs_run_current_when_there_is_one(tmp_path, job, command):
    app, stubs, log = tmp_path / "hometown", tmp_path / "bin", tmp_path / "log"
    (app / "releases" / "a").mkdir(parents=True)
    stubs.mkdir()
    (stubs / "su").write_text('#!/bin/sh\nshift 4\nexec sh -c "$1"\n')          # su -s /bin/sh hometown -c CMD
    (stubs / "python3").write_text('#!/bin/sh\necho "ran $* in $(pwd -P)"\n')
    for stub in stubs.iterdir():
        stub.chmod(0o755)
    env = {"PATH": f"{stubs}:{os.environ['PATH']}", "CONF": str(tmp_path / "none"), "LOG": str(log)}
    text = read("ops", f"hometown-{job}").replace("/opt/hometown", str(app))

    def ran():
        log.write_text("")
        subprocess.run(["sh", "-c", text], env=env, check=True)
        return log.read_text()

    real = os.path.realpath(app)
    assert f"ran manage.py {command} in {real}\n" in ran()
    (app / "current").symlink_to("releases/a")
    assert f"ran manage.py {command} in {real}/releases/a\n" in ran()


def test_ci_runs_the_rehearsal_as_release():
    job = read(".github", "workflows", "ci.yml").split("\n  release:\n", 1)[1].split("\n\n", 1)[0]
    assert "name:" not in job.split("steps:")[0], "the check's name is the job id, which the host's registry lists in checks="
    assert "sh /src/deploy/rehearse.sh" in job and "fetch-depth: 0" in job
    assert re.search(r"^HA_DEPLOY_SHA=[0-9a-f]{40}$", read("deploy", "rehearse.sh"), re.M)

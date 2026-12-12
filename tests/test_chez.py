"""Recipient derivation from an age identity file (chez.recipient_of)."""

from dotfiles.utils import platforms
from dotfiles.utils.common import chez

KEY_MATERIAL = "AGE-SECRET-KEY-1" + "Q" * 58   # built at runtime: the full key format never appears in the source


def _result(code: int = 0, out: str = "") -> platforms.Result:
    return platforms.Result(code, out, "")


def test_recipient_of_prefers_the_age_cli(tmp_path, monkeypatch):
    identity = tmp_path / "key.txt"
    identity.write_text(f"# public key: age1fromcomment\n{KEY_MATERIAL}\n", encoding="utf-8")
    calls = []

    def fake_run(cmd, **kw):
        calls.append(cmd)
        return _result(0, "age1derived\n")

    monkeypatch.setattr(chez.platforms, "run", fake_run)
    assert chez.recipient_of(identity) == "age1derived"
    assert calls == [["age-keygen", "-y", str(identity)]]


def test_recipient_of_reads_the_public_key_comment_without_age(tmp_path, monkeypatch):
    identity = tmp_path / "key.txt"
    identity.write_text(f"# created: 2026-01-01T00:00:00Z\n# public key: age1fromcomment\n{KEY_MATERIAL}\n",
                        encoding="utf-8")
    monkeypatch.setattr(chez.platforms, "run", lambda cmd, **kw: _result(127))
    assert chez.recipient_of(identity) == "age1fromcomment"


def test_recipient_of_supports_post_quantum_identities(tmp_path, monkeypatch):
    pq = "age1pq1" + "q" * 20
    identity = tmp_path / "key.txt"
    identity.write_text(f"# public key: {pq}\nAGE-SECRET-KEY-PQ-1{'Q' * 56}\n", encoding="utf-8")
    monkeypatch.setattr(chez.platforms, "run", lambda cmd, **kw: _result(127))
    assert chez.recipient_of(identity) == pq


def test_recipient_of_falls_back_to_chezmoi(tmp_path, monkeypatch):
    identity = tmp_path / "key.txt"
    identity.write_text(KEY_MATERIAL + "\n", encoding="utf-8")

    def fake_run(cmd, **kw):
        return _result(127) if cmd[0] == "age-keygen" else _result(0, "age1fromchezmoi\n")

    monkeypatch.setattr(chez.platforms, "run", fake_run)
    assert chez.recipient_of(identity) == "age1fromchezmoi"


def test_recipient_of_returns_none_when_it_cannot_derive(tmp_path, monkeypatch):
    identity = tmp_path / "key.txt"
    identity.write_text(KEY_MATERIAL + "\n", encoding="utf-8")
    monkeypatch.setattr(chez.platforms, "run", lambda cmd, **kw: _result(127))
    assert chez.recipient_of(identity) is None


def test_recipient_of_missing_file(tmp_path, monkeypatch):
    monkeypatch.setattr(chez.platforms, "run", lambda cmd, **kw: _result(127))
    assert chez.recipient_of(tmp_path / "missing") is None

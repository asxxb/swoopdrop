"""Tests for language normalization and prompt naming."""

import pytest

from swoopdrop.brain.prompt import _language_hint
from swoopdrop.languages import language_name, normalize_language


def test_normalize_language_accepts_iso_and_auto():
    assert normalize_language(None) == ""
    assert normalize_language("") == ""
    assert normalize_language("auto") == ""
    assert normalize_language("AUTO") == ""
    assert normalize_language("ES") == "es"
    assert normalize_language("pt_br") == "pt"


def test_normalize_language_rejects_bad_codes():
    for bad in ("english", "123", "es!", "e"):
        with pytest.raises(ValueError):
            normalize_language(bad)


def test_language_name_and_prompt_hint():
    assert language_name("es") == "Spanish"
    assert language_name("pt-BR") == "Portuguese (Brazil)"
    assert language_name("xx") == "xx"
    assert _language_hint("") == ""
    assert "Spanish" in _language_hint("es")

"""Tests for transcript cleaning and spoken stop-word detection."""

from swoopdrop.audio.utterance import clean_transcript, is_stop


def test_clean_transcript_strips_non_speech_tags():
    assert clean_transcript(" [BLANK_AUDIO]  ") == ""
    assert clean_transcript("(music) open Safari [laughter]") == "open Safari"
    assert clean_transcript("♪ click next") == "click next"


def test_is_stop_recognizes_whole_utterance_stop_words():
    for phrase in ("stop", "Stop.", "cancel", "never mind!", "para", "arrête", "stopp"):
        assert is_stop(phrase), phrase
    for phrase in ("stop the music in Spotify", "click Stop Recording", "", "hello"):
        assert not is_stop(phrase), phrase

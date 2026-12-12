from subconscious_engine.model_text import ModelTextFilter, clean_model_text

BAR = "\uff5c"  # full-width vertical line, as DeepSeek writes its special tokens
OPEN = f"<{BAR}DSML{BAR}function_calls>"
CLOSE = f"</{BAR}DSML{BAR}function_calls>"
INVOKE = f'<{BAR}DSML{BAR}invoke name="list_scans">\n</{BAR}DSML{BAR}invoke>'


def stream(chunks):
    f = ModelTextFilter()
    return "".join(f.feed(c) for c in chunks) + f.flush()


def test_clean_removes_a_trailing_marker_and_whole_blocks():
    said = "Let me first check if DiskPulse has any information.\n\n"
    assert clean_model_text(said + f"<{BAR}DSML{BAR}function_calls") == said.rstrip()
    assert clean_model_text(said + OPEN + INVOKE + CLOSE + " Done.") == said + " Done."
    assert clean_model_text("a <|tool_calls_begin|>{call}<|tool_calls_end|> b") == "a  b"
    assert clean_model_text(f"done<{BAR}end\u2581of\u2581sentence{BAR}>") == "done"
    # ordinary text with angle brackets or pipes is left alone
    for text in ("x < y and a | b", "<div>|</div>", "| a | b |\n|---|---|", ""):
        assert clean_model_text(text) == text


def test_stream_never_shows_a_marker_split_across_chunks():
    said = "Let me check C: first."
    marker = f"<{BAR}DSML{BAR}function_calls"
    for size in (1, 2, 3, 5, 8):
        chunks = [(said + marker)[i:i + size] for i in range(0, len(said + marker), size)]
        out = stream(chunks)
        assert out == said, (size, out)
        assert BAR not in out


def test_stream_drops_the_block_and_keeps_text_after_it():
    text = "Before. " + OPEN + INVOKE + CLOSE + "After."
    for size in (1, 4, 7, 100):
        out = stream([text[i:i + size] for i in range(0, len(text), size)])
        assert out == "Before. After.", (size, out)


def test_stream_releases_a_held_angle_bracket_that_was_not_a_marker():
    assert stream(["a <", "b> c"]) == "a <b> c"
    assert stream(["x <"]) == "x <"
    assert stream(["1 <", "| 2"]) == "1 <| 2"

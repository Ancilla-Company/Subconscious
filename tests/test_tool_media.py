import base64

from pydantic_ai import BinaryContent, ToolReturn
from pydantic_ai.messages import ModelRequest, UserPromptPart

from subconscious_engine.media.tool_media import (
    MediaPart, MediaPolicy, attach_media, parse_part, prune_stale_media, shape_text_result,
    shape_tool_result, split_media,
)

PNG = base64.b64encode(b"\x89PNG\r\n\x1a\n" + b"0" * 32).decode()


def image(label="screen", mime="image/png"):
    return {"kind": "image", "mime": mime, "data": PNG, "width": 10, "height": 5, "label": label}


def test_result_without_media_is_returned_untouched():
    result = {"ok": True, "n": 1}
    assert shape_tool_result(result, MediaPolicy(vision=True)) is result
    assert shape_tool_result("plain text", MediaPolicy()) == "plain text"


def test_a_model_that_sees_gets_the_image_and_a_text_summary():
    shaped = shape_tool_result({"ok": True, "media": [image()]}, MediaPolicy(vision=True))
    assert isinstance(shaped, ToolReturn)
    assert shaped.return_value["ok"] is True
    assert shaped.return_value["media"] == [
        {"kind": "image", "mime": "image/png", "attached": True, "size": "10x5", "label": "screen"}]
    assert isinstance(shaped.content[0], str)
    binary = shaped.content[1]
    assert isinstance(binary, BinaryContent) and binary.media_type == "image/png"
    assert "base64" not in str(shaped.return_value)


def test_a_model_that_cannot_see_gets_text_and_a_note_never_bytes():
    shaped = shape_tool_result({"ok": True, "media": [image()]}, MediaPolicy(vision=False))
    assert isinstance(shaped, dict)
    assert shaped["media"][0]["attached"] is False
    assert "cannot take that input" in shaped["media_notes"][0]
    assert PNG not in str(shaped)


def test_video_needs_video_support_even_when_images_are_supported():
    clip = {"kind": "video", "mime": "video/mp4", "data": PNG}
    vision_only = shape_tool_result({"media": [clip]}, MediaPolicy(vision=True))
    assert isinstance(vision_only, dict) and vision_only["media"][0]["attached"] is False
    both = shape_tool_result({"media": [clip]}, MediaPolicy(vision=True, video=True))
    assert isinstance(both, ToolReturn) and both.content[1].media_type == "video/mp4"


def test_bad_parts_are_dropped_with_a_note_and_the_rest_survive():
    result = {"media": [image(), {"kind": "image", "mime": "image/bmp", "data": PNG},
                        {"kind": "image", "mime": "image/png", "data": "!!not base64!!"}, "nope"]}
    rest, parts, problems = split_media(result)
    assert rest == {} and len(parts) == 1 and len(problems) == 3
    shaped = shape_tool_result(result, MediaPolicy(vision=True))
    assert isinstance(shaped, ToolReturn) and len(shaped.return_value["media_notes"]) == 3


def test_oversized_and_excess_parts_are_refused():
    big = base64.b64encode(b"x" * (3 * 1024 * 1024 + 1)).decode()
    try:
        parse_part({"kind": "image", "mime": "image/png", "data": big})
    except ValueError as error:
        assert "larger" in str(error)
    else:
        raise AssertionError("expected a size error")
    _, parts, problems = split_media({"media": [image() for _ in range(10)]})
    assert len(parts) == 6 and any("first 6" in item for item in problems)


def test_attach_media_round_trips_the_wire_format():
    _, parts, _ = split_media({"media": [image()]})
    again, parts_again, _ = split_media(attach_media({"ok": True}, parts))
    assert again == {"ok": True} and parts_again == parts
    assert attach_media({"ok": True}, []) == {"ok": True}


def test_text_results_from_remote_nodes_are_shaped_too():
    part = MediaPart("image", "image/png", b"x", 1, 1, "remote screen")
    assert shape_text_result("hello", [], MediaPolicy()) == "hello"
    shaped = shape_text_result("hello", [part], MediaPolicy(vision=True))
    assert isinstance(shaped, ToolReturn) and shaped.return_value == "hello"
    blind = shape_text_result("hello", [part], MediaPolicy())
    assert isinstance(blind, str) and "withheld" in blind


def test_policy_counts_only_an_explicit_yes():
    class Caps:
        def __init__(self, **flags):
            self.flags = flags

        def supports(self, flag):
            return self.flags.get(flag) is True

    assert MediaPolicy.from_capabilities(None) == MediaPolicy()
    assert MediaPolicy.from_capabilities(Caps(vision=None)) == MediaPolicy()
    assert MediaPolicy.from_capabilities(Caps(vision=True, video_input=True)) == MediaPolicy(True, True)


def test_only_the_newest_tool_image_stays_in_the_context():
    def request(index):
        return ModelRequest(parts=[UserPromptPart(content=[
            f"media {index}", BinaryContent(b"x", media_type="image/png", identifier="tool-media:1")])])

    other = ModelRequest(parts=[UserPromptPart(content=["user attached", BinaryContent(
        b"y", media_type="image/png", identifier="photo.png")])])
    messages = [other, request(1), request(2), request(3)]
    pruned = prune_stale_media(keep=1)(messages)
    kept = [item for message in pruned for part in message.parts for item in part.content
            if isinstance(item, BinaryContent)]
    assert [item.identifier for item in kept] == ["photo.png", "tool-media:1"]
    placeholders = [item for message in pruned for part in message.parts for item in part.content
                    if isinstance(item, str) and "removed" in item]
    assert len(placeholders) == 2
    assert messages[1].parts[0].content[1].identifier == "tool-media:1"  # the input is not mutated

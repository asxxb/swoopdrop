"""The client's OS: macOS."""

from __future__ import annotations

PLATFORMS = ("macos",)
PLATFORM_NAMES = {"macos": "macOS"}


def local_platform() -> str:
    """The brain's own OS: macOS."""
    return "macos"


def resolve_platform(platform: str | None) -> str:
    if platform is None:
        return local_platform()
    if platform not in PLATFORMS:
        raise ValueError(f"unknown platform {platform!r}")
    return platform

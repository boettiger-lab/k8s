"""TiTiler with named colormaps kept in a bucket.

The image's app (titiler.application.main), with one change: `colormap_name`
also accepts names that are not built into rio-tiler. Such a name is fetched
as <TITILER_COLORMAP_URL>/<name>.json and kept in memory, so a colormap is
added by uploading its file, with no redeploy or restart. If that server cannot
be reached, the name is fetched from TITILER_COLORMAP_BACKUP_URL when one is set.

The file is a JSON object of pixel value to colour, in the same form as the
inline `colormap` parameter, for example {"7008": "#cbffab", "7009": [203,
255, 171, 255]}. Keys may be any integers, so a categorical layer with
sparse class codes (LANDFIRE EVT's 7008 to 9xxx) works. A list of
[[min, max], colour] intervals also works.

Built-in names (viridis, rdylgn, ...) are looked up first and are never
fetched. A name is lowercase letters, digits, '.', '_' and '-', such as
"landfire-landfire-2016-evt--evt". Give a changed colormap a new name: the tile cache
keys on the URL, so tiles drawn with the old file stay cached.

Run with uvicorn as `colormaps_bucket:app`.
"""

import http.client
import json
import logging
import os
import re
import time
import urllib.error
import urllib.request
from collections.abc import Sequence
from typing import Annotated

from fastapi import HTTPException, Query
from rio_tiler.colormap import cmap as builtin_cmaps
from rio_tiler.colormap import parse_color
from titiler.application.main import app
from titiler.core.dependencies import ColorMapParams

log = logging.getLogger(__name__)

BASE_URL = os.environ["TITILER_COLORMAP_URL"].rstrip("/")
# A copy of the same files, read only when BASE_URL fails. Optional.
BACKUP_URL = os.environ.get("TITILER_COLORMAP_BACKUP_URL", "").rstrip("/")
# Seconds to wait for each server
TIMEOUT = 5
# How long a fetched colormap is kept before it is read again
TTL = float(os.environ.get("TITILER_COLORMAP_TTL", "3600"))
# How long a name the bucket does not have is remembered as missing
MISSING_TTL = 60.0
MAX_BYTES = 4_000_000

NAME = re.compile(r"^[a-z0-9][a-z0-9._-]{0,127}$")
BUILTIN = set(builtin_cmaps.list())

_cache = {}  # name -> (expires, colormap or None if missing)


def parse_colormap(text):
    """Parse colormap JSON as titiler parses the inline `colormap` parameter."""
    cm = json.loads(
        text, object_hook=lambda x: {int(k): parse_color(v) for k, v in x.items()}
    )
    if isinstance(cm, Sequence):
        cm = [(tuple(inter), parse_color(v)) for (inter, v) in cm]
    if not cm:
        raise ValueError("empty colormap")
    return cm


def read_file(url):
    """The file's bytes, or None if the server says there is no such file."""
    try:
        with urllib.request.urlopen(url, timeout=TIMEOUT) as r:
            body = r.read(MAX_BYTES + 1)
            # read(n) returns a cut-off download without an error
            if r.length and len(body) <= MAX_BYTES:
                raise http.client.IncompleteRead(body, r.length)
            return body
    except urllib.error.HTTPError as e:
        if e.code in (403, 404):
            return None
        raise


def fetch_colormap(name):
    """The colormap stored as <name>.json, or None if the bucket has no such file."""
    url = f"{BASE_URL}/{name}.json"
    try:
        body = read_file(url)
        if body is None:
            return None
    except (OSError, http.client.HTTPException) as e:
        log.warning("colormap %s: %s", url, e)
        body = None
        if BACKUP_URL:
            url = f"{BACKUP_URL}/{name}.json"
            try:
                body = read_file(url)
            except (OSError, http.client.HTTPException) as e2:
                log.warning("colormap %s: %s", url, e2)
        # The backup can lag, so a file it lacks may still exist: not a bad name
        if body is None:
            raise HTTPException(502, f"Could not fetch colormap {name}") from e
    if len(body) > MAX_BYTES:
        raise HTTPException(500, f"Colormap {name} is larger than {MAX_BYTES} bytes")
    try:
        return parse_colormap(body)
    except (ValueError, TypeError, KeyError) as e:
        log.warning("colormap %s: %s", url, e)
        raise HTTPException(500, f"Colormap {name} is not a valid colormap") from e


def named_colormap(name):
    if name in BUILTIN:
        return builtin_cmaps.get(name)
    if not NAME.match(name):
        raise HTTPException(400, f"Invalid colormap name: {name}")
    now = time.monotonic()
    hit = _cache.get(name)
    if hit is None or hit[0] < now:
        cm = fetch_colormap(name)
        hit = (now + (TTL if cm is not None else MISSING_TTL), cm)
        _cache[name] = hit
    if hit[1] is None:
        raise HTTPException(400, f"Invalid colormap name: {name}")
    return hit[1]


def colormap_params(
    colormap_name: Annotated[
        str | None,
        Query(description="Colormap name: built in, or a file in the colormap bucket"),
    ] = None,
    colormap: Annotated[
        str | None, Query(description="JSON encoded custom Colormap")
    ] = None,
):
    if colormap_name:
        return named_colormap(colormap_name)
    return ColorMapParams(colormap_name=None, colormap=colormap)


# Every tiler endpoint takes its colormap from ColorMapParams
app.dependency_overrides[ColorMapParams] = colormap_params


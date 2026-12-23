#!/usr/bin/env python3
"""Records the YouTube fixtures of EchoTests (EchoTests/Fixtures/youtube) live, then
prunes them: only the keys the EchoKit parsers walk are kept (search item renderers,
playabilityStatus, streamingData.hlsManifestUrl, videoDetails, responseContext.visitorData),
thumbnails, menus, tracking and logging data are dropped, and the caller's IP in the
googlevideo URLs is replaced by a documentation address. Each file stays under 200 KB.

Usage: python3 -I tools/youtube-fixtures.py            (everything; web-search-sets.json keeps thumbnails and views)
       python3 -I tools/youtube-fixtures.py hls-audio  (only hls-audio.m3u8, the group-234 media playlist)
Signed out, no cookies: the requests are those of EchoKit/YouTube (clients from GlassTube).
"""
import json, os, re, sys, urllib.error, urllib.parse, urllib.request

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "EchoTests", "Fixtures", "youtube")
WEB_KEY = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"
WWW = "https://www.youtube.com/youtubei/v1"
MUSIC = "https://music.youtube.com/youtubei/v1"
WEB_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
VIS_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
PROD_UA = "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
SONGS = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
LONG = "EgIYAg%3D%3D"  # WEB search: videos over 20 minutes
ORIGIN = "https://www.youtube.com"


def post(url, headers, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", **headers})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        sys.exit(f"HTTP {e.code} for {url}")


def get(url, ua):
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": ua}), timeout=20) as r:
        return r.read().decode()


def music_search(q):
    v = "1.20261210.01.00"
    return post(f"{MUSIC}/search?key={WEB_KEY}&prettyPrint=false",
                {"Origin": "https://music.youtube.com", "User-Agent": WEB_UA,
                 "X-YouTube-Client-Name": "67", "X-YouTube-Client-Version": v},
                {"context": {"client": {"clientName": "WEB_REMIX", "clientVersion": v, "hl": "en", "gl": "US"}},
                 "query": q, "params": SONGS})


def web_search(q, params=None):
    v = "2.20260708.00.00"
    body = {"context": {"client": {"hl": "en", "gl": "US", "clientName": "WEB", "clientVersion": v}}, "query": q}
    if params:
        body["params"] = params
    return post(f"{WWW}/search?key={WEB_KEY}",
                {"X-YouTube-Client-Name": "1", "X-YouTube-Client-Version": v, "Origin": ORIGIN, "User-Agent": WEB_UA},
                body)


def player(client, vid, visitor=None):
    if client == "VISIONOS":
        c = {"clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
             "userAgent": VIS_UA, "osName": "visionOS", "osVersion": "26.5.23O471"}
        h = {"X-YouTube-Client-Name": "101", "X-YouTube-Client-Version": "1.02", "User-Agent": VIS_UA, "Origin": ORIGIN}
    else:
        c = {"clientName": "IOS_PRODUCER", "clientVersion": "0.147.945", "deviceMake": "Apple", "deviceModel": "iPhone16,2",
             "osName": "iPhone", "osVersion": "18.3.2.22D82"}
        h = {"X-YouTube-Client-Name": "92", "X-YouTube-Client-Version": "0.147.945", "User-Agent": PROD_UA, "Origin": ORIGIN}
    if visitor:
        c["visitorData"] = visitor
        h["X-Goog-Visitor-Id"] = visitor
    return post(f"{WWW}/player?key={WEB_KEY}&prettyPrint=false", h,
                {"context": {"client": c}, "videoId": vid, "racyCheckOk": True, "contentCheckOk": True,
                 "playbackContext": {"contentPlaybackContext": {"html5Preference": "HTML5_PREF_WANTS"}}})


# MARK: Pruning

DROPPED = {
    "thumbnail", "thumbnails", "menu", "trackingParams", "clickTrackingParams", "loggingDirectives", "accessibility",
    "accessibilityData", "thumbnailOverlays", "richThumbnail", "detailedMetadataSnippets", "channelThumbnailSupportedRenderers",
    "inlinePlaybackEndpoint", "avatar", "searchVideoResultEntityKey", "commandMetadata", "overlay", "contentImage",
    "frameworkUpdates", "topbar", "header", "refinements", "estimatedResults", "serviceTrackingParams", "mainAppWebResponseContext",
    "webResponseContextExtensionData", "badges", "publishedTimeText", "viewCountText", "shortViewCountText", "longBylineText",
    "shortBylineText", "showActionMenu", "expandableMetadata", "searchPivotEndpoint", "rendererContext", "image",
}
KEPT_ITEMS = {"musicResponsiveListItemRenderer", "videoRenderer", "lockupViewModel"}
# The sets search also keeps what its cards show: thumbnails and view counts.
SETS_DROPPED = DROPPED - {"thumbnail", "thumbnails", "viewCountText", "contentImage", "image"}


def strip(o, dropped=DROPPED):
    if isinstance(o, dict):
        return {k: strip(v, dropped) for k, v in o.items() if k not in dropped}
    if isinstance(o, list):
        return [strip(v, dropped) for v in o]
    return o


def keep_items(o, dropped=DROPPED):
    """Search responses: shelves keep only the result renderers the parser reads."""
    if isinstance(o, dict):
        return {k: keep_items(v, dropped) for k, v in o.items()}
    if isinstance(o, list):
        out = []
        for v in o:
            if isinstance(v, dict) and len(v) == 1:
                (key, inner), = v.items()
                if key.endswith("Renderer") or key.endswith("ViewModel"):
                    if key in KEPT_ITEMS:
                        out.append({key: strip(inner, dropped)})
                        continue
                    if not contains_any(inner, KEPT_ITEMS):
                        continue
            out.append(keep_items(v, dropped))
        return out
    return o


def contains_any(o, keys):
    if isinstance(o, dict):
        return any(k in keys or contains_any(v, keys) for k, v in o.items())
    if isinstance(o, list):
        return any(contains_any(v, keys) for v in o)
    return False


def prune_search(js, dropped=DROPPED):
    return {"responseContext": {"visitorData": js["responseContext"].get("visitorData")},
            "contents": keep_items(js.get("contents"), dropped)}


def prune_player(js):
    out = {"responseContext": {"visitorData": js.get("responseContext", {}).get("visitorData")},
           "playabilityStatus": strip(js.get("playabilityStatus"))}
    sd = js.get("streamingData")
    if sd:
        audio = [{k: f[k] for k in ("itag", "mimeType", "bitrate", "approxDurationMs") if k in f}
                 for f in sd.get("adaptiveFormats", []) if f.get("mimeType", "").startswith("audio/")]
        out["streamingData"] = {k: sd[k] for k in ("expiresInSeconds", "hlsManifestUrl") if k in sd}
        out["streamingData"]["adaptiveFormats"] = audio
    vd = js.get("videoDetails")
    if vd:
        out["videoDetails"] = {k: vd[k] for k in ("videoId", "title", "lengthSeconds", "channelId", "author", "isLiveContent") if k in vd}
    return out


def redact(text):
    text = re.sub(r"/ip/[0-9a-fA-F.:%]+/", "/ip/203.0.113.1/", text)
    return re.sub(r"([?&]ip=)[0-9a-fA-F.:%]+", r"\g<1>203.0.113.1", text)


def save(name, value):
    text = redact(value if isinstance(value, str) else json.dumps(value, ensure_ascii=False, separators=(",", ":")))
    with open(os.path.join(OUT, name), "w") as f:
        f.write(text)
    size = len(text.encode())
    print(f"{name}: {size // 1024} KB")
    assert size < 200_000, name


def audio_playlist(master_text, master_url):
    """The group-234 (AAC-LC) media playlist of a master, as the app downloads it."""
    for line in master_text.splitlines():
        if line.startswith("#EXT-X-MEDIA:") and 'GROUP-ID="234"' in line:
            uri = re.search(r'URI="([^"]+)"', line).group(1)
            return get(urllib.parse.urljoin(master_url, uri), PROD_UA)
    sys.exit("no GROUP-ID 234 in the master")


def record_audio_playlist():
    master_url = player("IOS_PRODUCER", "0m3oEecqkLU")["streamingData"]["hlsManifestUrl"]
    save("hls-audio.m3u8", audio_playlist(get(master_url, PROD_UA), master_url))


def main():
    os.makedirs(OUT, exist_ok=True)
    if sys.argv[1:] == ["hls-audio"]:
        record_audio_playlist()
        return
    music = music_search("Labrinth Jealous")
    save("music-search.json", prune_search(music))
    save("music-search-isrc.json", prune_search(music_search("GBDUW0600009")))
    web = web_search("Labrinth Jealous")
    save("web-search.json", prune_search(web))
    save("web-search-sets.json", prune_search(web_search("amelie lens boiler room", LONG), SETS_DROPPED))
    visitor = web["responseContext"]["visitorData"]
    art = "0m3oEecqkLU"  # Labrinth – Jealous, the art track
    producer = player("IOS_PRODUCER", art)
    save("player-ios-producer.json", prune_player(producer))
    vision = player("VISIONOS", art, visitor)
    save("player-visionos.json", prune_player(vision))
    save("player-login-required.json", prune_player(player("VISIONOS", art)))  # no visitorData: bot check
    save("player-unavailable.json", prune_player(player("IOS_PRODUCER", "aaaaaaaaaaa")))
    master_url = producer["streamingData"]["hlsManifestUrl"]
    master = get(master_url, PROD_UA)
    save("hls-master.m3u8", master)
    save("hls-audio.m3u8", audio_playlist(master, master_url))


if __name__ == "__main__":
    main()

"""Writes "Start Sunshine", the ready-made shortcut that Share automation adds (docs/PROJECT.md), unsigned:

    When any of APPS is opened (off until the user turns it on in Shortcuts: iOS adds automations switched off)
    Get Current App
    Is Screen Shared, for the current app
    If yes: nothing. Otherwise: Start Sharing, then open the current app, whatever the answer.

Usage: python3 start-sunshine-shortcut.py unsigned.shortcut
Then on a Mac: shortcuts sign --mode anyone --input unsigned.shortcut --output "Start Sunshine.shortcut" (Apple gets a
copy), open it, Add Shortcut, Share, Copy iCloud Link. That link goes into `ShareAutomationSteps.shortcut`. It's a copy:
changing the shortcut takes a new link, and the link ends when its owner stops sharing it.
"""
import plistlib
import sys
import uuid

BUNDLE = "com.graftedsoftware.sunshine"
TEAM = "75JK4JUR43"
APPLE = "0000000000"

# Name, bundle ID and team ID, from each App Store page and the maker's website (apple-app-site-association; for
# Chrome, Brave and Firefox Focus the maker's team ID; Apple's own apps have none). Popular apps that people may want to
# monitor. One that isn't installed does no harm, and one that isn't chosen in App Monitoring is never asked about: the
# shortcut runs and does nothing (`CoveredApps`). Not here: Safari, which has its extension, and Messages and Mail.
APPS = [
    # Social and messages
    ("Instagram", "com.burbn.instagram", "MH9GU9K5PX"),
    ("TikTok", "com.zhiliaoapp.musically", "MJ797D8U6F"),
    ("Snapchat", "com.toyopagroup.picaboo", "3MY7A92V5W"),
    ("Facebook", "com.facebook.Facebook", "T84QZS65DQ"),
    ("X", "com.atebits.Tweetie2", "8248RGMF2D"),
    ("Reddit", "com.reddit.Reddit", "2TDUX39LX8"),
    ("Threads", "com.burbn.barcelona", "MH9GU9K5PX"),
    ("Pinterest", "pinterest", "RFSNDFBV8N"),
    ("Tumblr", "com.tumblr.tumblr", "84Q69XA6W4"),
    ("Bluesky", "xyz.blueskyweb.app", "B3LX46C5HS"),
    ("Mastodon", "org.joinmastodon.app", "5Z4GVSS33P"),
    ("Truth Social", "com.tmediatech.truthsocial", "2HAHKXVK67"),
    ("BeReal", "AlexisBarreyat.BeReal", "SYYHV8RW83"),
    ("Lemon8", "com.bd.nproject", "T5C4RC54A6"),
    ("rednote", "com.xingin.discover", "6E5E8VY4L7"),
    ("Yubo", "co.yellw.Yellow", "H6LLY5H5T2"),
    ("VSCO", "co.visualsupply.cam", "NCGELS6998"),
    ("Flickr", "com.yahoo.flickr", "J5NGRVA7HQ"),
    ("Imgur", "imgurmobile", "Q9SM2F33Y6"),
    ("9GAG", "com.9gag.ios.mobile", "3X53CJD4HG"),
    ("iFunny", "ru.flysoft.ifunny", "8CYDH55V7V"),
    ("Quora", "com.quora.app.mobile", "FGJBMX4XZF"),
    ("Substack", "com.substack.Substack", "7DGN24C3GR"),
    ("Patreon", "com.patreon.iphone", "KGU8RNSN6W"),
    ("Discord", "com.hammerandchisel.discord", "53Q6R32WPB"),
    ("Telegram", "ph.telegra.Telegraph", "C67CF9S4VU"),
    ("WhatsApp", "net.whatsapp.WhatsApp", "UKFA9XBX6K"),
    ("Messenger", "com.facebook.Messenger", "T84QZS65DQ"),
    ("Signal", "org.whispersystems.signal", "U68MSDN6DR"),
    ("Kik", "com.kik.chat", "NNXL87L6MJ"),
    ("LINE", "jp.naver.line", "ZW4U99SQQ3"),
    ("WeChat", "com.tencent.xin", "532LCLCWL8"),
    ("Azar", "com.hpcnt.azar", "7PZ7AG6K6T"),
    # Video and music
    ("YouTube", "com.google.ios.youtube", "EQHXZ8M8AV"),
    ("YouTube Music", "com.google.ios.youtubemusic", "EQHXZ8M8AV"),
    ("YouTube TV", "com.google.ios.youtubeunplugged", "EQHXZ8M8AV"),
    ("Twitch", "tv.twitch", "K6AZ33YM5B"),
    ("Kick", "com.kick.mobile", "3FQ3GVMB8M"),
    ("Rumble", "com.rumble.battles", "ML9GQV73M6"),
    ("Vimeo", "com.vimeo", "36H3ADA95Y"),
    ("Dailymotion", "com.dailymotion.dailymotion", "2QS9CREZT2"),
    ("BIGO LIVE", "sg.bigo.live", "92LYFY28ZA"),
    ("Netflix", "com.netflix.Netflix", "GN37K848D7"),
    ("Hulu", "com.hulu.plus", "ZUW57S6CYF"),
    ("HBO Max", "com.wbd.stream", "72XN96Y3B5"),
    ("Prime Video", "com.amazon.aiv.AIVApp", "J7P34ALZ5R"),
    ("Disney+", "com.disney.disneyplus", "WZ62FEL3UG"),
    ("Paramount+", "com.cbsvideo.app", "H443NM7F8H"),
    ("Peacock", "com.peacocktv.peacock", "W76B757YRY"),
    ("Crunchyroll", "com.crunchyroll.iphone", "GSSZ29HN22"),
    ("Tubi", "com.adrise.tubitv", "3RT6Z533P8"),
    ("Pluto TV", "tv.pluto.ios", "8J2UZ42BMU"),
    ("Plex", "com.plexapp.plex", "64UQD6MX6T"),
    ("STARZ", "com.starz.starzplay", "X688N6C5W3"),
    ("MGM+", "com.epix.epixnow", "8TTJV5B2U3"),
    ("ReelShort", "com.newleaf.app.ios.vic", "6DYJ82YMKF"),
    ("Spotify", "com.spotify.client", "8W66MEA7DD"),
    ("TV", "com.apple.tv", APPLE),
    ("iTunes Store", "com.apple.MobileStore", APPLE),
    # Browsers, search and AI
    ("Chrome", "com.google.chrome.ios", "EQHXZ8M8AV"),
    ("Google", "com.google.GoogleMobile", "EQHXZ8M8AV"),
    ("Firefox", "org.mozilla.ios.Firefox", "43AQ936H96"),
    ("Firefox Focus", "org.mozilla.ios.Focus", "43AQ936H96"),
    ("DuckDuckGo", "com.duckduckgo.mobile.ios", "HKE973VLUW"),
    ("Edge", "com.microsoft.msedge", "SGGM6D27TK"),
    ("Brave", "com.brave.ios.browser", "KL8N8XSYF4"),
    ("Arc Search", "company.thebrowser.ArcMobile2", "S6N382Y83G"),
    ("Ecosia", "com.ecosia.ecosiaapp", "33YMRSYD2L"),
    ("Onion Browser", "com.miketigas.OnionBrowser", "68QUP6KP2C"),
    ("Bing", "com.microsoft.bing", "SGGM6D27TK"),
    ("Yahoo", "com.yahoo.frontpage", "QS9LQ3Q4ZB"),
    ("ChatGPT", "com.openai.chat", "2DC432GLL2"),
    ("Claude", "com.anthropic.claude", "Q6L2SF6YDW"),
    ("Gemini", "com.google.gemini", "EQHXZ8M8AV"),
    ("Grok", "ai.x.GrokApp", "N66CZ3Y3BX"),
    ("Meta AI", "com.facebook.stellaapp", "T84QZS65DQ"),
    ("DeepSeek", "com.deepseek.chat", "NAN929V4UM"),
    ("Perplexity", "ai.perplexity.app", "7S8W4W365S"),
    ("Character.AI", "ai.character.app", "F3455PK7NK"),
    ("Replika", "ai.replika.app", "CB8NVQ8UT6"),
    # Dating
    ("Tinder", "com.cardify.tinder", "825DDA558L"),
    ("Bumble", "com.moxco.bumble", "8QRHA24EHD"),
    ("Hinge", "co.hinge.mobile.ios", "ZJ7R546CUS"),
    ("Match", "com.match.match.com", "WNB4FWZXV6"),
    ("OkCupid", "com.okcupid.app", "UW93SC9KA8"),
    ("Plenty of Fish", "com.pof.mobileapp.iphone", "25DBB538FQ"),
    ("Badoo", "com.badoo.Badoo", "KNH8H96PY6"),
    ("Boo", "enterprises.dating.boo", "XJ232FGD6H"),
    ("Feeld", "com.3nder.threender", "ZW52DEQT56"),
    ("Grindr", "com.grindrguy.grindrx", "FPRFH6UX32"),
    ("HER", "com.dattch.dattch", "HPP4AZ423W"),
    # Shops, reading, files and games
    ("Amazon", "com.amazon.Amazon", "94KV3E626L"),
    ("eBay", "com.ebay.iphone", "T4JAZKL6NS"),
    ("Etsy", "com.etsy.etsyforios", "3CUB372VC3"),
    ("SHEIN", "zzkko.com.ZZKKO", "HV95DQGN23"),
    ("Temu", "com.einnovation.temu", "7UUJS488DP"),
    ("Target", "com.target.Target", "D9LCY75JDG"),
    ("Walmart", "com.walmart.electronics", "74G6H8XY8B"),
    ("App Store", "com.apple.AppStore", APPLE),
    ("Books", "com.apple.iBooks", APPLE),
    ("News", "com.apple.news", APPLE),
    ("Kindle", "com.amazon.Lassen", "J7P34ALZ5R"),
    ("Audible", "com.audible.iphone", "5WD9C99DFM"),
    ("Wattpad", "com.fivemobile.wattpad", "ASCV9UT9Y6"),
    ("WebNovel", "com.webnovel.reader", "35TFACG957"),
    ("Inkitt", "com.inkitt.app.hermione", "74U9W27Y38"),
    ("Photos", "com.apple.mobileslideshow", APPLE),
    ("Google Photos", "com.google.photos", "EQHXZ8M8AV"),
    ("Google Drive", "com.google.Drive", "EQHXZ8M8AV"),
    ("Dropbox", "com.getdropbox.Dropbox", "8KM394JM3R"),
    ("Documents", "com.readdle.ReaddleDocsIPad", "ZP57X7RMPT"),
    ("MEGA", "mega.ios", "T9RH74Y7L9"),
    ("Roblox", "com.roblox.robloxmobile", "7L5Z22E4SQ"),
]


def uid(name):
    """The same in every version, so a new one replaces the old one's parts."""
    return str(uuid.uuid5(uuid.UUID("5d0e2b3a-6f0c-4d6e-9f4e-0b8f6a4c2d10"), name)).upper()


def action(identifier, **parameters):
    return {"WFWorkflowActionIdentifier": identifier, "WFWorkflowActionParameters": parameters}


def intent(name, key, **parameters):
    descriptor = {"TeamIdentifier": TEAM, "BundleIdentifier": BUNDLE, "Name": "Sunshine", "AppIntentIdentifier": name}
    return action(f"{BUNDLE}.{name}", UUID=uid(key), AppIntentDescriptor=descriptor, **parameters)


def output(key, name):
    return {"OutputUUID": uid(key), "Type": "ActionOutput", "OutputName": name}


def attachment(value):
    return {"Value": value, "WFSerializationType": "WFTextTokenAttachment"}


def text(before, value):
    return {
        "Value": {"string": f"{before}\ufffc", "attachmentsByRange": {f"{{{len(before)}, 1}}": value}},
        "WFSerializationType": "WFTextTokenString",
    }


current_app = output("current", "Current App")
branch = uid("if")
shortcut = {
    "WFWorkflowTriggers": [{
        "WFTriggerIdentifier": "WFAppInFocusTrigger",
        "WFTriggerUUID": uid("trigger"),
        "WFTriggerSerializedParameters": {"WFSelectedApps": [
            {"Name": name, "BundleIdentifier": bundle, "TeamIdentifier": team} for name, bundle, team in APPS
        ]},
    }],
    # No setup questions, though one can ask for the automation's switch ({"Category": "Trigger", "TriggerUUID": …,
    # "ParameterKey": "__enabled__", "Text": …}): in field testing Add Shortcut did nothing on that page (Dec 23).
    "WFWorkflowImportQuestions": [],
    "WFWorkflowActions": [
        action("is.workflow.actions.getcurrentapp", UUID=uid("current")),
        # "app:" tells Sunshine that it's this shortcut even if there's no name after it (`IsScreenSharedIntent`).
        intent("IsScreenSharedIntent", "shared", app=text("app:", current_app)),
        action(
            "is.workflow.actions.conditional", GroupingIdentifier=branch, WFControlFlowMode=0, WFCondition=4,
            WFInput={"Type": "Variable", "Variable": attachment(output("shared", "Is Screen Shared"))},
        ),
        action("is.workflow.actions.nothing", UUID=uid("nothing")),
        action("is.workflow.actions.conditional", GroupingIdentifier=branch, WFControlFlowMode=1),
        intent("StartSharingIntent", "start"),
        action("is.workflow.actions.openapp", UUID=uid("open"), WFSelectedApp=attachment(current_app)),
        action("is.workflow.actions.conditional", GroupingIdentifier=branch, WFControlFlowMode=2, UUID=uid("end")),
    ],
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 2071128575, "WFWorkflowIconGlyphNumber": 61440},
    "WFWorkflowClientVersion": "5037.111",
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowTypes": ["WFWorkflowTypeShowInSearch"],
    "WFWorkflowInputContentItemClasses": ["WFAppContentItem"],
    "WFWorkflowOutputContentItemClasses": [],
    "WFQuickActionSurfaces": [],
    "WFWorkflowHasOutputFallback": False,
    "WFWorkflowHasShortcutInputVariables": False,
}

with open(sys.argv[1], "wb") as f:
    plistlib.dump(shortcut, f, fmt=plistlib.FMT_BINARY)

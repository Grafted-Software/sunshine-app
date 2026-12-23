"""Writes "Start Sunshine", the ready-made shortcut that Share automation adds (docs/PROJECT.md), unsigned:

    When any of APPS is opened (off until the shortcut's setup page turns it on: iOS adds automations switched off)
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
# Chrome and Brave the maker's team ID; Apple's own apps have none). An app that isn't installed does no harm.
# Sunshine asks once per app whether it's monitored (`ShortcutQuestion`), so one too many costs one No. Not here: other
# messengers and shops, which nearly everyone would have to answer for, and Safari, which has its extension.
APPS = [
    ("Instagram", "com.burbn.instagram", "MH9GU9K5PX"),
    ("YouTube", "com.google.ios.youtube", "EQHXZ8M8AV"),
    ("TikTok", "com.zhiliaoapp.musically", "MJ797D8U6F"),
    ("Snapchat", "com.toyopagroup.picaboo", "3MY7A92V5W"),
    ("Facebook", "com.facebook.Facebook", "T84QZS65DQ"),
    ("X", "com.atebits.Tweetie2", "8248RGMF2D"),
    ("Reddit", "com.reddit.Reddit", "2TDUX39LX8"),
    ("Threads", "com.burbn.barcelona", "MH9GU9K5PX"),
    ("Pinterest", "pinterest", "RFSNDFBV8N"),
    ("Tumblr", "com.tumblr.tumblr", "84Q69XA6W4"),
    ("Bluesky", "xyz.blueskyweb.app", "B3LX46C5HS"),
    ("Twitch", "tv.twitch", "K6AZ33YM5B"),
    ("Discord", "com.hammerandchisel.discord", "53Q6R32WPB"),
    ("Telegram", "ph.telegra.Telegraph", "C67CF9S4VU"),
    ("Chrome", "com.google.chrome.ios", "EQHXZ8M8AV"),
    ("Google", "com.google.GoogleMobile", "EQHXZ8M8AV"),
    ("Firefox", "org.mozilla.ios.Firefox", "43AQ936H96"),
    ("DuckDuckGo", "com.duckduckgo.mobile.ios", "HKE973VLUW"),
    ("Edge", "com.microsoft.msedge", "SGGM6D27TK"),
    ("Brave", "com.brave.ios.browser", "KL8N8XSYF4"),
    ("Netflix", "com.netflix.Netflix", "GN37K848D7"),
    ("Hulu", "com.hulu.plus", "ZUW57S6CYF"),
    ("HBO Max", "com.wbd.stream", "72XN96Y3B5"),
    ("Prime Video", "com.amazon.aiv.AIVApp", "J7P34ALZ5R"),
    ("TV", "com.apple.tv", APPLE),
    ("iTunes Store", "com.apple.MobileStore", APPLE),
    ("App Store", "com.apple.AppStore", APPLE),
]
SETUP = "Turn on Automation, so Sunshine asks to share your screen when you open apps like Instagram and YouTube."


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


def text(value):
    return {
        "Value": {"string": "\ufffc", "attachmentsByRange": {"{0, 1}": value}},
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
    # The switch only: a question for the apps takes a single one. Left off here: preset to on, it stayed off.
    "WFWorkflowImportQuestions": [
        {"Category": "Trigger", "TriggerUUID": uid("trigger"), "ParameterKey": "__enabled__", "Text": SETUP}
    ],
    "WFWorkflowActions": [
        action("is.workflow.actions.getcurrentapp", UUID=uid("current")),
        intent("IsScreenSharedIntent", "shared", app=text(current_app)),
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

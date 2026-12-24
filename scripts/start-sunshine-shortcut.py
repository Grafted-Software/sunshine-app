"""Writes "Start Sunshine", the ready-made shortcut that Share automation adds (docs/PROJECT.md), unsigned:

    When any app in ShieldConfig/ShortcutApps.txt is opened (iOS adds it switched off: the user turns it on in Shortcuts)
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
from pathlib import Path

BUNDLE = "com.graftedsoftware.sunshine"
TEAM = "75JK4JUR43"

APPS = [
    line.split("\t")
    for line in (Path(__file__).parent.parent / "ShieldConfig/ShortcutApps.txt").read_text().splitlines()
    if "\t" in line
]


def uid(name):
    """The same every time, so two versions differ only in what was changed."""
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

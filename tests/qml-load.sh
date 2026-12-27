#!/bin/sh
# tests/qml-load.sh - really load the patched Home screen and our pages in Qt, tap on the tiles and look for
# QML errors. A patch that Qt refuses (a reserved name, for example) leaves the car without a Home screen, and
# qmllint does not see it.
# The stock files are not in this repo: small stand-ins hold the lines that the patcher looks for.
# Needs qmlscene or qml (Qt 5 or 6). Without one the test is skipped, unless QML_LOAD_REQUIRED=1.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
QML=""
for q in ${QML_RUNNER:-} /usr/lib/qt5/bin/qmlscene qmlscene qml; do
    if command -v "$q" >/dev/null 2>&1; then QML=$q; break; fi
done
if [ -z "$QML" ] || ! command -v cc >/dev/null 2>&1; then
    [ "${QML_LOAD_REQUIRED:-0}" = 0 ] || { echo "FAIL: qmlscene or cc is missing" >&2; exit 1; }
    echo "qml-load.sh: skipped (no qmlscene or cc)"; exit 0
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; cat "$TMP/log" >&2 2>/dev/null || true; exit 1; }

# ---- what the stock files import ----
M="$TMP/import/Stock"; mkdir -p "$M" "$TMP/stock/component" "$TMP/stock/HomeScreen" "$TMP/out"
cat > "$M/qmldir" <<'EOF2'
module Stock
QRootScreen 1.0 QRootScreen.qml
Q_ThemeImage 1.0 Q_ThemeImage.qml
QText 1.0 QText.qml
HMIEVENTS 1.0 hmievents.js
singleton QML_Handler 1.0 QML_Handler.qml
singleton HomeThemeHelper 1.0 HomeThemeHelper.qml
singleton AppHomeModel 1.0 AppHomeModel.qml
EOF2
printf 'import QtQuick 2.0\nItem { width: 1920; height: 720 }\n' > "$M/QRootScreen.qml"
printf 'import QtQuick 2.0\nImage { property string themeSource: "" }\n' > "$M/Q_ThemeImage.qml"
printf 'import QtQuick 2.0\nText { }\n' > "$M/QText.qml"
printf '.pragma library\nvar EVT_MAIN_LIST_ITEMCLICKED = 1\nvar EVT_HOME_SOUND_BEEP_PLAY = 2\n' > "$M/hmievents.js"
printf 'pragma Singleton\nimport QtQuick 2.0\nQtObject { property color normalTextColor: "white" }\n' > "$M/HomeThemeHelper.qml"
printf 'pragma Singleton\nimport QtQuick 2.0\nQtObject { property int last: -1; function qmlSendEvtKey(e, v) { if (e === 1) last = v } }\n' > "$M/QML_Handler.qml"
printf 'pragma Singleton\nimport QtQuick 2.0\nQtObject { property bool isAtOtherApp: false; property string language: "en_GB"; property int textUpdate: 0 }\n' > "$M/AppHomeModel.qml"

mkdir -p "$TMP/import/HMIEVENTS"; cp "$M/hmievents.js" "$TMP/import/HMIEVENTS/"
printf 'module HMIEVENTS\nHMIEVENTS 1.0 hmievents.js\n' > "$TMP/import/HMIEVENTS/qmldir"
# Our files, with the paths of the car: the panels stand four folders deep and import /rw_data/ioniqapp/ui
UI="$TMP/rw_data/ioniqapp/ui"; mkdir -p "$UI" "$TMP/app/share/AW/qml"; cp "$ROOT"/ui/*.qml "$ROOT"/ui/*.js "$UI/"
cp "$ROOT"/ui/Ioniq*Panel.qml "$TMP/app/share/AW/qml/"

cat > "$TMP/stock/component/QMenuPageNoDrag.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
Item {
    id: root
    width: 1920; height: 600
    property int pageIndex: 0
    property var pageModel
    property string imageP: ""
    signal itemClicked(int _itemID, bool _isLong)
    Repeater {
        model: root.pageModel
        delegate: Item {
        id: itemContent
        width: 240; height: 260; x: index * 240
        property bool atPressState: true
        }
    }
}
EOF2
cat > "$TMP/stock/HomeScreen/QHMI_HomeScreenMain_Advanced.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
import "../component"
QRootScreen {
    id: mainScreen
    property int totalPagesNormalMode: 1
    property int allMenuIndex: 0
    property alias page: page1
    ListModel {
        id: tiles
        ListElement { itemID: 5; name: "Radio"; visible: true }
        ListElement { itemID: 0; name: ""; visible: false }
        ListElement { itemID: 0; name: ""; visible: false }
        ListElement { itemID: 0; name: ""; visible: false }
    }
    function getPageDisplayListModel(p) { return p === 0 ? tiles : null }
    function updateDisplayList(index) {
        // Checking condition to prevent reload list.
        return index
    }
    signal menuListUpdated()
    signal requestUpdatePageIndexChanged()
    Connections {
        target: mainScreen
        ignoreUnknownSignals: true
        onMenuListUpdated: {
        }
        onRequestUpdatePageIndexChanged: {
        }
    }
                QMenuPageNoDrag {
                    id: page1
                    pageModel: tiles
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
                QMenuPageNoDrag {
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
                QMenuPageNoDrag {
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
}
EOF2

# ---- the driver: taps like a finger would, then reports ----
cat > "$TMP/main.qml" <<EOF2
import QtQuick 2.0
import Stock 1.0
Item {
    id: top
    width: 1920; height: 720
    property var home: loader.item
    property int step: 0
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function pageReady(name) {	// the Loader that the patch added
        for (var i = 0; i < home.children.length; i++) {
            var c = home.children[i]
            if (c.source !== undefined && ("" + c.source).indexOf(name) >= 0) return c.status === Loader.Ready && c.visible
        }
        return false
    }
    Loader { id: loader; source: "HomeScreen/QHMI_HomeScreenMain_Advanced.qml" }
    Loader { id: fuel; visible: false; source: "share/AW/qml/IoniqFuelPanel.qml" }
    Loader { id: split; visible: false; source: "share/AW/qml/IoniqSplitPanel.qml" }
    Timer {
        interval: 700; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) {
                check(loader.status === Loader.Ready, "Home loads")
                check(fuel.status === Loader.Ready, "fuel panel loads")
                check(split.status === Loader.Ready, "EV panel loads")
                if (!home) { Qt.quit(); return }
                check(home.page.ioniqControlSlot === 1 && home.page.ioniqTermSlot === 2, "both tiles have a place")
                home.page.itemClicked(5, false)
                check(QML_Handler.last === 5, "a stock tile still works")
                home.page.itemClicked(99001, false)
                check(home.ioniqControlOpen && QML_Handler.last === 5, "Control opens")
            } else if (step === 3) {
                check(pageReady("IoniqControlApp.qml"), "Control loads")
                AppHomeModel.isAtOtherApp = true
                check(!home.ioniqControlOpen, "Control closes for another app")
                AppHomeModel.isAtOtherApp = false
                home.page.itemClicked(99002, false)
                check(home.ioniqTerminalOpen, "Terminal opens")
            } else if (step === 5) {
                check(pageReady("IoniqTerminalApp.qml"), "Terminal loads")
                Qt.quit()
            }
        }
    }
}
EOF2

cc -O1 "$ROOT/backend/ioniq-qmlpatch.c" -o "$TMP/patcher"
run() {  # label, folder with add-ons
    "$TMP/patcher" "$TMP/stock" "$TMP/out" "" "" "file://$UI" "$2" > "$TMP/log" 2>&1 || fail "$1: patcher"
    rm -rf "$TMP/app/component" "$TMP/app/HomeScreen"; mkdir -p "$TMP/app/component" "$TMP/app/HomeScreen"
    cp "$TMP/out/QMenuPageNoDrag.qml" "$TMP/app/component/"; cp "$TMP/out/QHMI_HomeScreenMain_Advanced.qml" "$TMP/app/HomeScreen/"
    cp "$TMP/main.qml" "$TMP/app/"
    QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_LOGGING_TO_CONSOLE=1 QT_FORCE_STDERR_LOGGING=1 QML_XHR_ALLOW_FILE_READ=1 LC_ALL=C.UTF-8 \
        "$QML" -I "$TMP/import" "$TMP/app/main.qml" > "$TMP/log" 2>&1 &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 40 ]; do sleep 1; n=$((n + 1)); done
    if [ "$n" = 40 ]; then kill "$pid" 2>/dev/null || true; fail "$1: did not end"; fi
    wait "$pid" || fail "$1: exit code"
    ! grep -q 'CHECK bad' "$TMP/log" || fail "$1"
    [ "$(grep -c 'CHECK ok' "$TMP/log")" = 10 ] || fail "$1: not every check ran"
    if grep -E 'ReferenceError|TypeError|SyntaxError|is not a type|FINAL|Cannot assign|non-existent|is not installed|Unable to assign|is overridden|Duplicate' "$TMP/log" > "$TMP/errors"; then
        fail "$1: QML errors"
    fi
}
mkdir -p "$TMP/none" "$TMP/addons/sample"
run "plain" "$TMP/none"
printf 'NAME=Sample App\nPAGE=Main.qml\nICON=icon.png\n' > "$TMP/addons/sample/addon.conf"
printf 'import QtQuick 2.0\nItem {}\n' > "$TMP/addons/sample/Main.qml"; printf 'PNG' > "$TMP/addons/sample/icon.png"
run "with an add-on" "$TMP/addons"
echo "qml-load.sh: ALL PASS ($QML)"

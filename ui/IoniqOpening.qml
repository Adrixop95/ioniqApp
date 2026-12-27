import QtQuick 2.0

// Full screen on Home while CarPlay or Android Auto is on its way: what is done, what is still missing, and what
// the driver can do. Loaded by the patched Home screen, which calls tapped() and sets homeGone.
//  - after a tap on the tile that still shows Home after 0.6 s
//  - when the session breaks off while CarPlay is in front: the car goes Home, and CarPlay comes back by itself
//  - whenever the car waits for CarPlay's picture (/api/carplay/opening), so also after the star button
// The projection comes in front of Home by itself. The page closes when it does, on Close, or after a minute.
Item {
    id: page
    property bool homeGone: false
    property int tapId: 0           // 8 = Android Auto, 9 = CarPlay, 0 = no tap is open
    property int phase: 0           // 1 = the car is opening CarPlay, 2 = the phone did not answer, 3 = it broke off
    property int stage: 0           // 0 = no phone, 1 = found, 2 = gets the Wi-Fi details, 3 = session is on
    property int seconds: 0
    property bool closed: false     // by the driver or the time limit, until the next press
    property var words: ({})
    property bool shown: !homeGone && !closed && (phase > 0 || linger.running || (tapId > 0 && !tapDelay.running))
    readonly property int limit: 60

    function say(key, english) { return words && words[key] ? "" + words[key] : english }
    function get(path, done) {
        var xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            var d = null
            try { d = JSON.parse(xhr.responseText) } catch (e) {}
            done(d)
        }
        try { xhr.open("GET", "http://127.0.0.1:8787" + path, true); xhr.send(null) } catch (e) { done(null) }
    }
    function loadWords() { get("/api/carplay/wait?extra=100", function(d) { if (d && d.texts) words = d.texts }) }
    function tapped(id) {
        tapId = 0; noteDelay.stop()
        if (id !== 8 && id !== 9) return
        closed = false; hold.stop(); seconds = 0; tapId = id
        tapDelay.restart(); noteDelay.restart()
    }
    // One at a time: with a backend that hangs they would queue up in front of the taps
    property var pollXhr: null
    property int pollAge: 0
    function poll() {
        if (pollXhr) {
            pollAge = pollAge + 1
            if (pollAge < 7) return
            var old = pollXhr
            pollXhr = null
            try { old.abort() } catch (e) {}
        }
        pollAge = 0
        var xhr = new XMLHttpRequest()
        pollXhr = xhr
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE || pollXhr !== xhr) return
            pollXhr = null
            var d = null
            try { d = JSON.parse(xhr.responseText) } catch (e) {}
            if (d && !homeGone) took(d)
        }
        try { xhr.open("GET", "http://127.0.0.1:8787/api/carplay/opening", true); xhr.send(null) } catch (e) { pollXhr = null }
    }
    function close() { closed = true; hold.restart(); tapId = 0; noteDelay.stop(); linger.stop() }
    function closeByDriver() { close(); get("/api/carplay/wait?extra=102", function(d) {}) }
    function took(d) {
        var p = d && d.opening ? d.opening : 0
        if (p > 0 && phase === 0 && !tapId && !hold.running) { closed = false; seconds = 0 }   // a new press, not from the tile
        if (p === 3 && phase !== 3 && !tapId && !closed) {
            seconds = 0
            get("/api/carplay/wait?extra=101", function(d) {})
        }
        if (p === 0 && phase > 0) linger.restart()    // the phone has the screen, CarPlay is drawn in a moment
        phase = p
        stage = d && d.stage ? d.stage : 0
    }

    onHomeGoneChanged: if (homeGone) { tapId = 0; if (!closed) phase = 0; noteDelay.stop(); linger.stop() }
    onShownChanged: if (shown) loadWords()
    Component.onCompleted: loadWords()

    Timer { id: tapDelay; interval: 600 }
    Timer { id: linger; interval: 2500 }
    Timer { id: hold; interval: 15000 }     // closed: what the car still does for the same press does not open it again
    Timer {
        // The backend notes the tap and opens the projection as soon as it is ready
        id: noteDelay; interval: 1500
        onTriggered: if (!page.homeGone) page.get("/api/carplay/wait?extra=" + page.tapId, function(d) {})
    }
    Timer {
        interval: 700; repeat: true; running: !page.homeGone
        onTriggered: page.poll()
    }
    Timer {
        interval: 1000; repeat: true; running: page.shown
        onTriggered: { page.seconds = page.seconds + 1; if (page.seconds >= page.limit) page.closeByDriver() }
    }

    Rectangle {
        anchors.fill: parent
        visible: page.shown
        color: "#000000"
        MouseArea { anchors.fill: parent }      // no taps on the tiles behind it

        Column {
            anchors.centerIn: parent
            spacing: 34
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: page.tapId === 8 && page.phase === 0 ? "Android Auto" : "Apple CarPlay"
                color: "#FFFFFF"; font.pixelSize: 54
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 18
                Repeater {
                    model: 3
                    Rectangle {
                        width: 16; height: 16; radius: 8; color: "#FFFFFF"; opacity: 0.25
                        SequentialAnimation on opacity {
                            running: page.shown; loops: Animation.Infinite
                            PauseAnimation { duration: index * 200 }
                            NumberAnimation { to: 1; duration: 300 }
                            NumberAnimation { to: 0.25; duration: 300 }
                            PauseAnimation { duration: 600 - index * 200 }
                        }
                    }
                }
            }
            Column {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 16
                Repeater {
                    // [text while it is going on, text when done, done from this stage on]
                    model: [
                        [page.say("phone", "Looking for the phone"), page.say("phone_ok", "Phone found"), 1],
                        [page.say("link", "Connecting over Wi-Fi"), page.say("link_ok", "Connected"), 3],
                        [page.say("picture", "Waiting for the picture from the phone"), "", 9]
                    ]
                    Row {
                        property bool done: page.stage >= modelData[2]
                        property bool now: !done && (index === 0 || page.stage >= (index === 1 ? 1 : 3))
                        spacing: 20
                        opacity: done || now ? 1 : 0.35
                        Rectangle {
                            width: 26; height: 26; radius: 13
                            anchors.verticalCenter: parent.verticalCenter
                            color: done ? "#34C759" : "transparent"
                            border.width: 3; border.color: done ? "#34C759" : now ? "#FFFFFF" : "#808080"
                        }
                        Text { text: done ? modelData[1] : modelData[0]; color: "#FFFFFF"; font.pixelSize: 34 }
                    }
                }
            }
            Text {
                width: 1300; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.WordWrap
                height: 90
                color: "#FFCC00"; font.pixelSize: 30
                text: page.phase === 3 && page.seconds < 20
                        ? page.say("lost", "The connection broke off. CarPlay comes back by itself.")
                    : page.phase === 2 || (page.stage === 3 && page.seconds >= 12)
                        ? page.say("no_answer", "The phone is not answering. Unlock it, the car keeps trying.")
                    : page.stage === 0 && page.seconds >= 8
                        ? page.say("no_phone", "No phone yet. Is Bluetooth on, and is the phone in the car?")
                    : page.stage > 0 && page.stage < 3 && page.seconds >= 20
                        ? page.say("slow", "This takes longer than usual. Is Wi-Fi on in the phone?") : ""
            }
        }
        Text {
            anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: 40
            text: page.seconds + " s"; color: "#808080"; font.pixelSize: 26
        }
        Rectangle {
            anchors.right: parent.right; anchors.bottom: parent.bottom; anchors.margins: 30
            width: closeText.width + 80; height: 84; radius: 16
            color: closeArea.pressed ? "#505050" : "#262626"
            Text { id: closeText; anchors.centerIn: parent; text: page.say("close", "Close"); color: "#FFFFFF"; font.pixelSize: 30 }
            MouseArea { id: closeArea; anchors.fill: parent; onClicked: page.closeByDriver() }
        }
    }
}

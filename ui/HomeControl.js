.pragma library
// Home owns the current brand and add-on list. The separate editor uses the
// same library instance, including after the Home page goes out of view.
var brand = "hyundai"
var modelName = ""
var addons = []

function tile(id, title, icon) {
    return {itemID: id, label: title, localIcon: icon, visible: true, visibleForEdit: true}
}

function tool(id, label, name, skin) {
    var base = "file:///rw_data/ioniqapp/ui/icon_ioniq_" + name
    if (skin === "_new2" && name === "control" && modelName === "elantra")
        skin = "_new2_elantra"
    var row = tile(id, label, base + skin + ".png")
    if (skin === "_kia_day") row.nightIcon = base + "_kia_night.png"
    return row
}

function rows(home, args) {
    if (home) {
        brand = home.ioniqHomeBrand || "hyundai"
        modelName = home.ioniqHomeModel || ""
        addons = home.ioniqAddons || []
    }
    var newTheme = args.indexOf("-gui:1") >= 0
    var skin = newTheme ? "_new2" : ""
    var label = newTheme ? "Hyundai Control" : "IONIQ Control"
    if (brand === "genesis" || args.indexOf("-gui:2") >= 0) {
        skin = "_genesis"
        label = "Genesis Control"
    } else if (brand === "kia_blue") {
        skin = "_kia_day"
        label = "Kia Control"
    } else if (brand === "kia") {
        skin = "_kia"
        label = "Kia Control"
    }

    var apps = [tool(99001, label, "control", skin), tool(99002, "Terminal", "terminal", skin)]
    // The loader numbers add-ons alphabetically. Save the folder so that
    // installing another add-on doesn't change the order in the editor.
    for (var j = 0; j < addons.length; j++) {
        var addon = addons[j]
        var dir = addon.page.split("/")
        var row = tile(99010 + j, addon.name, addon.icon)
        row.layoutKey = "addon:" + dir[dir.length - 2]
        apps.push(row)
    }
    return apps
}

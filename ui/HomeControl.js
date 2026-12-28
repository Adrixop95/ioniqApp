.pragma library
// Home owns the current brand and add-on list. The separate editor uses the
// same library instance, including after the Home page goes out of view.
var brand = "hyundai"
var modelName = ""
var addons = []

function tile(id, title, icon) {
    return {itemID: id, label: title, localIcon: icon, visible: true, visibleForEdit: true}
}

function rows(home, args) {
    if (home) {
        brand = home.ioniqHomeBrand || "hyundai"
        modelName = home.ioniqHomeModel || ""
        addons = home.ioniqAddons || []
    }
    var ui = "file:///rw_data/ioniqapp/ui/"
    var kia = brand === "kia"
    var newTheme = args.indexOf("-gui:1") >= 0
    var skin = kia ? "_kia" : newTheme ? "_new2" : ""
    var controlSkin = skin === "_new2" && modelName === "elantra" ? "_new2_elantra" : skin
    var label = kia ? "Kia Control" : newTheme ? "Hyundai Control" : "IONIQ Control"
    var apps = [
        tile(99001, label, ui + "icon_ioniq_control" + controlSkin + ".png"),
        tile(99002, "Terminal", ui + "icon_ioniq_terminal" + skin + ".png")
    ]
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

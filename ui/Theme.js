.pragma library
/*
 * Theme.js - Single source of truth for all IONIQ/Kia Control, Terminal,
 * TouchKeyboard, and SplitPanel colors (strict ES5 for Qt 5.4 / Gen5W_L).
 *
 * Edit any hex color below to retheme all QML surfaces at once:
 *   - KIA           : always-dark neon purple / violet (Kia new2.0 chrome)
 *   - KIA_BLUE      : always-dark Kia Eco cobalt blue (Kia eco3.0 EV6 chrome)
 *   - HYUNDAI_DAY   : eco3.0 light mode (#GUI_DAY)
 *   - HYUNDAI_NIGHT : eco3.0 dark mode (#GUI_NIGHT)
 */

var KIA_BLUE = {
    bg:             "#0A1019",
    titleBg:        "#0F1724",
    railBg:         "#0C131E",
    railActiveBg:   "#152540",
    rowPressed:     "#1B3052",
    cardBg:         "#111B2B",
    divider:        "#1E2E47",
    dividerStrong:  "#2B4063",
    btnBg:          "#152236",
    btnBorder:      "#324B75",
    btnPressed:     "#1E365E",
    text:           "#E8EFFA",
    textStrong:     "#FFFFFF",
    textSub:        "#8FA4C4",
    accent:         "#4A8FE7",
    accentPressed:  "#2E6FD8",
    teal:           "#52B8D8",
    warn:           "#F59E0B",
    warnBg:         "#26F59E0B",
    danger:         "#EF5350",
    switchOff:      "#2A3B55",
    toastBg:        "#162844",
    toastErrBg:     "#7F1D1D",
    toastOk:        "#8EC2FF",
    titleShadow:    "#48000000",
    scrimKb:        "#B804080F",
    scrimModal:     "#B804080F",
    scrimBusy:      "#A804080F",

    // Terminal surface
    termBg:         "#070C14",
    termFg:         "#E8F0FC",
    termConnecting: "#8FA4C4",
    keyBg:          "#162338",
    keyFuncBg:      "#101A2A",
    keyBorder:      "#2D4468",

    // Touch keyboard overlay
    kbBg:           "#0D1522",
    kbBorder:       "#2B4063",
    kbKeyPressed:   "#1C3866",
    kbKeyPressBdr:  "#6AA9F5",
    kbInputBg:      "#080D16",

    // Split-screen EV dashboard
    splitInk:       "#E8EFFA",
    splitSoft:      "#8FA4C4",
    splitMark:      "#4A8FE7",
    splitInto:      "#52B8D8",
    splitPlate:     "#121E33",
    splitLine:      "#2B4063"
};

var KIA = {
    bg:             "#0E0B14",
    titleBg:        "#15101F",
    railBg:         "#120E1B",
    railActiveBg:   "#26173B",
    rowPressed:     "#311D4C",
    cardBg:         "#181324",
    divider:        "#282038",
    dividerStrong:  "#3A2D52",
    btnBg:          "#1E172D",
    btnBorder:      "#463663",
    btnPressed:     "#361F54",
    text:           "#EDE8F5",
    textStrong:     "#FFFFFF",
    textSub:        "#9E92B8",
    accent:         "#C04CFD",
    accentPressed:  "#8E28CC",
    teal:           "#F07EFF",
    warn:           "#FF8A3D",
    warnBg:         "#26FF8A3D",
    danger:         "#EF5350",
    switchOff:      "#382D4C",
    toastBg:        "#261A3B",
    toastErrBg:     "#7F1D1D",
    toastOk:        "#F0A8FF",
    titleShadow:    "#48000000",
    scrimKb:        "#B805030A",
    scrimModal:     "#B805030A",
    scrimBusy:      "#A805030A",

    // Terminal surface
    termBg:         "#09070F",
    termFg:         "#F0EAF8",
    termConnecting: "#9E92B8",
    keyBg:          "#201930",
    keyFuncBg:      "#171223",
    keyBorder:      "#3E3059",

    // Touch keyboard overlay
    kbBg:           "#130F1D",
    kbBorder:       "#3A2D52",
    kbKeyPressed:   "#382058",
    kbKeyPressBdr:  "#DF7CFF",
    kbInputBg:      "#0A0810",

    // Split-screen EV dashboard
    splitInk:       "#EDE8F5",
    splitSoft:      "#9E92B8",
    splitMark:      "#C04CFD",
    splitInto:      "#F07EFF",
    splitPlate:     "#1C142B",
    splitLine:      "#3A2D52"
};

var HYUNDAI_DAY = {
    bg:             "#F1F3F5",
    titleBg:        "#EAECEF",
    railBg:         "#ECEFF2",
    railActiveBg:   "#E2F2F8",
    rowPressed:     "#DCEEF6",
    cardBg:         "#F8FAFB",
    divider:        "#CFD6DC",
    dividerStrong:  "#BFC8D0",
    btnBg:          "#F4F6F8",
    btnBorder:      "#BDC6CE",
    btnPressed:     "#D9EEF7",
    text:           "#49565E",
    textStrong:     "#333F47",
    textSub:        "#738088",
    accent:         "#00A4E4",
    accentPressed:  "#0089C2",
    teal:           "#00B59A",
    warn:           "#D97706",
    warnBg:         "#1AD97706",
    danger:         "#C93B3B",
    switchOff:      "#C4CDD4",
    toastBg:        "#34414A",
    toastErrBg:     "#9B2C2C",
    toastOk:        "#7DD3FC",
    titleShadow:    "#18000000",
    scrimKb:        "#99202830",
    scrimModal:     "#88202830",
    scrimBusy:      "#77202830",

    // Terminal surface (stays dark for readability)
    termBg:         "#0C1118",
    termFg:         "#E2E8F0",
    termConnecting: "#64748b",
    keyBg:          "#F8FAFB",
    keyFuncBg:      "#DFE5EA",
    keyBorder:      "#C6CFD6",

    // Touch keyboard overlay
    kbBg:           "#EAEEF1",
    kbBorder:       "#C2CCD3",
    kbKeyPressed:   "#CFEFF9",
    kbKeyPressBdr:  "#00A8E8",
    kbInputBg:      "#FFFFFF",

    // Split-screen EV dashboard
    splitInk:       "#26363c",
    splitSoft:      "#62797f",
    splitMark:      "#7f9198",
    splitInto:      "#0b7f92",
    splitPlate:     "#12000000",
    splitLine:      "#30000000"
};

var HYUNDAI_NIGHT = {
    bg:             "#14191F",
    titleBg:        "#1B222A",
    railBg:         "#171D24",
    railActiveBg:   "#162A36",
    rowPressed:     "#1C3240",
    cardBg:         "#1C242D",
    divider:        "#2B3540",
    dividerStrong:  "#34414F",
    btnBg:          "#222B35",
    btnBorder:      "#3C4B5B",
    btnPressed:     "#1A3E52",
    text:           "#E8EEF2",
    textStrong:     "#FFFFFF",
    textSub:        "#8FA0AE",
    accent:         "#22B8EB",
    accentPressed:  "#0089C2",
    teal:           "#14D4B6",
    warn:           "#F59E0B",
    warnBg:         "#26F59E0B",
    danger:         "#EF5350",
    switchOff:      "#3A4652",
    toastBg:        "#243240",
    toastErrBg:     "#7F1D1D",
    toastOk:        "#7DD3FC",
    titleShadow:    "#40000000",
    scrimKb:        "#B8000000",
    scrimModal:     "#B8000000",
    scrimBusy:      "#A0000000",

    // Terminal surface
    termBg:         "#0C1118",
    termFg:         "#E2E8F0",
    termConnecting: "#64748b",
    keyBg:          "#222B35",
    keyFuncBg:      "#1B232C",
    keyBorder:      "#364453",

    // Touch keyboard overlay
    kbBg:           "#151B22",
    kbBorder:       "#2D3946",
    kbKeyPressed:   "#16465C",
    kbKeyPressBdr:  "#00A8E8",
    kbInputBg:      "#0F141A",

    // Split-screen EV dashboard
    splitInk:       "#e6edf2",
    splitSoft:      "#b6c1c8",
    splitMark:      "#8fa1ad",
    splitInto:      "#4fd3e0",
    splitPlate:     "#14ffffff",
    splitLine:      "#30ffffff"
};

function palette(brand, isDay) {
    if (brand === "kia_blue") return KIA_BLUE;
    if (brand === "kia" || brand === true) return KIA;
    return isDay ? HYUNDAI_DAY : HYUNDAI_NIGHT;
}

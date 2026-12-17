.pragma library

// Christmas theme state, shared by every Festive. forced: session toggle from the 2512 easter egg (null = follow the date).
var forced = null;

function on() {
    if (forced !== null)
        return forced;
    var d = new Date(), m = d.getMonth(), day = d.getDate();
    return (m === 11 && day >= 15) || (m === 0 && day === 1);   // Dec 15 .. Jan 1, box local date
}

function toggle() {
    forced = !on();
    return forced;
}

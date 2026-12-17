.pragma library
// Holds the one Disk object created in main.qml: pages are created by PageStack and cannot see main.qml ids.
var disk = null;
function set(d) { disk = d; }
function get() { return disk; }

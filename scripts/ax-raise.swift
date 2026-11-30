import ApplicationServices
let a = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!)
var v: CFTypeRef?
AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v)
for w in (v as? [AXUIElement]) ?? [] {
  print("raise", AXUIElementPerformAction(w, kAXRaiseAction as CFString).rawValue)
  print("main", AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue).rawValue)
}

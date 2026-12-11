# Pen input and a possible DriverKit extension

Current Mac pen injection uses CGEvent tablet/proximity effects. Source support for pressure and
tilt does not prove compatibility with every drawing application or physical pen/device pair.

DriverKit is not a current product dependency. A future virtual HID digitizer would be a separate
native effect/module, with its own entitlements, signed extension target, installation lifecycle
and device/application tests. Do not implement or require it merely to rename existing pen events.

Keep finger navigation, pen data and held-input reset distinct. Preserve the current authenticated
input channel and explicit user control. Any later DriverKit route must not change portable wire
semantics without a versioned contract. Platform support and physical evidence decide its exposure.

The earlier step-by-step extension setup and compatibility claims were removed because they were
not current verified deployment instructions. Recheck official SDK/entitlement requirements when
this becomes an approved implementation task.

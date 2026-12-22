# Window Kicker

<!-- impeccable:product-schema 1 -->

## Platform

macOS 15 and later, SwiftUI and AppKit.

## Users and purpose

People who use several AI subscriptions want to know when the next window
resets and start eligible unused windows while their Mac is awake. They should
be able to leave the app running and tell at a glance when a check needs help.

## Operating context

One icon opens a menu-bar popover. The app works with existing signed-in local
CLIs. No server, silent installations or stored credentials. Closing the popover
leaves the scheduler running. Quitting stops it. Open at Login is optional.

## Product principles

- Show the difference between an enabled schedule, a successful request and a verified active window.
- Keep sending opt-in and make pausing obvious and reversible.
- Respect account boundaries, weekly limits and provider-reported resets.
- Use native controls and readable labels in both appearances, with keyboard and VoiceOver access.

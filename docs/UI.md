# AO3Lib UI conventions

Prefer KOReader widgets and the shared helpers in [ao3lib/ui](../ao3lib/ui/).

## Labels and translations

- Match AO3 wording and capitalization for equivalent controls. Use sentence
  case for plugin-specific labels and start actions with a verb.
- Name the target when the context is ambiguous. Make clear whether an action
  affects local data or the AO3 account.
- Translate complete messages with `gettext` and interpolate values with
  `ffi/util.template` so translators can reorder placeholders.
- Preserve user-entered text, AO3 content, request values and stored identifiers
  when translating the interface.

## Menus and indicators

| Behavior | Presentation |
| --- | --- |
| Opens a submenu | Native arrow via `Widgets.submenu(label)` |
| Prompts for input or a choice | Ellipsis via `Widgets.dialog(label)` |
| Runs immediately | Plain label |
| Selected or included | Native checkmark or ✓ |
| Explicitly excluded | × |
| Unset | No marker |

- Apply indicators once, on the menu row. Keep destination titles plain.
  Let KOReader position and mirror submenu arrows.
- Show the current value in the right-hand column. Shorten it when space is
  limited so the row label stays readable.
- Mark the effective selection in single-choice lists, including defaults.

## Gestures and navigation

- Use [bindings.lua](../ao3lib/ui/bindings.lua) for configurable gestures.
  Respect disabled actions and derive hints from the active bindings.
- Keep essential actions reachable when users reassign gestures.
- Use [navigation.lua](../ao3lib/ui/navigation.lua) for AO3 windows. Show
  Close at the root and Back on nested screens. The header and physical
  Back key should return to the same parent.
- Preserve page, scroll position and unsaved input when returning. Refresh
  the current screen without adding a navigation step.

## Dialogs and feedback

- Use [widgets.lua](../ao3lib/ui/widgets.lua) for prompts and confirmations.
  Prefill existing values and validate input before requesting Wi-Fi.
- State what will change. Put **Cancel** first and label the confirmation
  button with the action it performs.
- Keep input and previous results available after a failed request. Distinguish
  failures from empty results and offer a retry when possible.
- Show progress for long operations and provide cancellation when supported.
  Avoid redrawing unchanged content on e-ink displays.

## Review checklist

- Check long translations, large fonts, narrow screens and mirrored layouts.
- Test default, swapped and disabled gestures, and physical Back where available.
- Verify cancellation, retry and state restoration after navigation.

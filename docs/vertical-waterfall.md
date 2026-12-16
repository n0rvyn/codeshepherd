# Vertical Waterfall interaction rules

This is the source of truth for the card viewport in **Sessions → Workflow → Vertical**. The rules define the intended behavior for [issue #64](https://github.com/n0rvyn/codeshepherd/issues/64) and future changes to this view.

## Reading and following activity

- The time axis, chart marks, connectors, and activity cards scroll together. A chart mark and its card refer to the same activity.
- Recorded activity determines the time range shared by the chart and the Full session navigator. While a turn waits for more activity, the chart holds its position and the Inspector can continue updating elapsed time.
- A newly visible activity at the live edge fades in with its chart mark and connector. Its card moves into place by four points. Activities arriving in the same update enter together. With Reduce Motion enabled, they appear immediately.
- **Follow Live** tracks the newest activity allowed by the current filters, including messages, Commands, and Hooks. It stays caught up when several activities arrive together or a layout update shifts the existing tail.
- When a followed session completes, keep the final card visible above the composer. Hide the vertical scrollbar during automatic following and jumps.
- Scrolling up to read older cards pauses Follow Live. Incoming activity leaves the reading position in place while following is paused. History and jump actions remain available after the session ends.
- When older records are loaded into the waterfall, preserve the reading position within the scrollable bounds.
- Filters and **Your messages** determine which cards are eligible for navigation. A jump can change the time range to reach its target while retaining those visibility settings.
- The Live activity type, agent and text filters apply together to the chart and cards. **All** clears the type filter. Closing search clears the query.
- Expand a shell command to read its output preview and exit code when recorded. **Show full output** opens the Inspector.
- Answer pending questions in place or in the Inspector. Both use the same draft for the request. Keep the original request visible until the server confirms the reply.

## Jump controls

- Put **Jump to latest message** immediately to the right of **Latest** in the Workflow toolbar. Keep both controls available for hands-on comparison. A future merge depends on the user's decision after trying both.
- **Latest** reveals the newest eligible activity card, including a Command or Hook. In a running session, it also restores Follow Live.
- In a completed session, **Latest** reaches the final rendered card in the latest time range and stays available while that card is clipped.
- **Jump to latest message** reveals the newest eligible message card and preserves the current Follow Live setting. A newer non-message card leaves that target unchanged.
- Determine arrival from the target card's rendered bounds inside the scrollable area above the composer. The latest time being in range is insufficient. Keep the relevant jump available if the target has yet to be reached. A card that fits must be fully visible at its destination. A card taller than the viewport must be scrollable through its bottom edge.

## Composer and Inspector

- Typing keeps the viewport in place and echoes keys promptly. When the user presses Return to submit a message, clear the composer immediately. Show its local pending card and jump to it in the first rendered update. If the visibility settings hide that card, leave the viewport in place.
- Reconcile the pending card with its confirmed activity so the message appears once. On failure, restore the unsent draft if the composer is empty. Keep any newer input in the composer. Sending preserves the selected Follow Live state.
- An open **Inspector** stays on its selected card during a jump or incoming activity. The selected card moves upward with the content and pins to the top when it reaches that edge. The pinned card and the jump destination must both remain usable.
- If manual scrolling takes the selected card out of view, **Locate in timeline** brings it back into view. The control hides once the selected card is visible.

## Acceptance

- For [#59](https://github.com/n0rvyn/codeshepherd/issues/59), follow a short Main agent message as the same item wraps. Grow the composer, select the latest card and expand it with the Inspector open. Verify the entire card fits above the composer when its height allows. Run `waterfall-navigation` with `CODESHEPHERD_VERIFY_COMPLETION_ONLY=1` and the isolated SessionChatFixture server.
- In a populated waterfall, place a Hook after the latest message and start with both offscreen. Click each toolbar control and verify the exact destination by card identity and rendered bounds. Repeat with the Inspector open and check its selected card and pin position.
- With a completed session and a composer tall enough to reproduce the reported clipping, verify that **Latest** reveals the complete final Hook card. Keep a path to the tail of a card taller than the viewport.
- Deliver a final message and turn completion together while following with the Inspector open. Verify that the final card stays fully visible. Scroll until the card is partially visible and verify that **Latest** restores it.
- Submit from an older scroll position while the runtime response is delayed. Verify the empty composer, local card, and jump before confirmation. Confirm that one card remains after acknowledgement, a rejected send restores the draft to an empty composer, and typing alone leaves the viewport in place. Check both Follow Live settings.
- In a long waterfall, verify that a burst of mixed activity stays visible with Follow Live on and leaves the reading position alone while paused. Check that loading older records preserves the reading position. Verify using the card viewport, with the same window size, appearance, filters, and fixture in before and after captures.

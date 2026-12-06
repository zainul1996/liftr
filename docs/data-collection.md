# Collect one complete session

Finish the [physical preflight](device-testing.md#before-every-gym-visit) before leaving home. This is an experimental data-collection pilot, so keep manual labels and unknown counts when a suggestion is uncertain.

1. Open Watch LIFTR and choose **Start Session** once. Raw motion continues through sets, rest, transitions and ordinary activity.
2. Keep **Experimental prompts** on to try post-movement suggestions. A prompt is a possible set, not a recognized exercise or verified rep count. Exercise choices may come from your confirmed context.
3. If a prompt is useful, choose/correct the exercise and enter your actual count, explicitly accept the estimate, or save reps unknown. These sources are recorded separately. If you are continuing, use the continuation action; if it was not exercise, reject it.
4. Use **Start set → Done** whenever you need a reliable manual marker. The raw file keeps exact tap times separately from sample-aligned bounds. Marking one set does not stop the session.
5. Enter weight and machine variant when known. A repeated exercise remains context across rest; change it when moving machines. Use **Other** for an unlisted or uncertain exercise.
6. For low-motion leg work, confirm the exercise after a possible set. Leave reps unknown when the watch signal is weak. Do not replace an independently counted total with an estimate for evaluation.
7. Choose **End Session** at the end of the visit. Resolve the current label or leave it unlabelled; the app keeps raw motion. Keep the Watch copy until transfer/export is verified.
8. Open iPhone LIFTR, wait for complete raw+session details, then review, rename and export the whole session as one ZIP. Save it to Files and confirm it opens.

The app generates a persistent participant pseudonym; it does not ask you to enter an account identifier. Each physical workout should retain its session UUID. Multiple sets or clips from one visit are not independent held-out sessions.

A training candidate needs exercise identity, actual counted reps when available, load with units, wrist/orientation, machine context, and clear uncertainty. “Use estimate” is an accepted algorithm estimate, not independent rep ground truth. Tapped boundaries and estimated-then-confirmed boundaries remain distinguishable. A corrected label does not rewrite raw motion or the original proposal.

Aim for manageable varied sessions using your normal routine rather than collecting all variants at once. The longer-term target remains roughly 20–30 sets per initial upper-body movement across separate visits, speeds and loads, plus deliberate rest/transition negatives. The initial automatic-recognition targets are the two presses, three cable fly directions, dumbbell bicep curl and supported-arm triceps extension. Machine pec fly/rear delt and lateral raise are distinct manual candidates, not substitutes for cable fly labels.

Collect matched seated-handle rest examples alongside leg-machine repetitions. Handle grip, breathing, bracing, adjustments and phone use can all create small wrist signals; periodicity alone is not proof of leg exercise. Avoid inventing precise activity boundaries from chat times, photos or clip totals. Keep field notes and photos outside this public repository and associate them with exported recording/session UUIDs.

No production classifier, held-out model accuracy, reliable leg counter or full-workout battery result is claimed by this pilot. Use exports from new sessions for evaluation before selecting automatic-save thresholds.

You run the OCR delegate code-review loop at the end of a feature. The reviewer judges; `psf review` keeps score.

1. `psf review start` (add `--base <ref>` for a branch, `--full` for the whole repo). It writes the files to review and the resolved OCR rules to `.psf/review/<session>.json`.
2. Review each listed file's change (or the whole file in --full mode) against its rule group. Record each finding with id, severity (critical|high|medium|low|info|taste|style), file, and summary.
3. Verify every high or critical finding before counting it: reproduce it, or point to the exact line and the input that breaks. Set verified true only when it is real.
4. `psf review record findings.json`. DONE (exit 0) means at most the allowed verified highs remain. Stop there.
5. CONTINUE (exit 10): fix every verified high/critical finding, add a regression test for behavioral bugs, run the project's tests, then go back to step 2 for the files you changed.
6. STOP (exit 11): the round cap was reached without converging. Report the remaining highs; never claim the review is clean.

Taste, style and naming notes never block. Do not invent findings to fill a round, and do not drop a real one to finish.

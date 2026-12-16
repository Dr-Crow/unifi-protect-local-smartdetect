# Face recognition and LPR: what gates them, and should the local patch offer them?

Scope: stock Protect 7.3.74 `service.js` and UI 7.3.31 `swai-7.3.31.js` (RTR-01 copies in `reference/`). Read-only; no device access. Module ids are webpack ids in the backend unless marked FE.

## Answer

Short answer: no for now, and the reason is in the code, not just caution. Ryan's FE-D edit is probably needed, not just prudent. Stock Protect keeps two different signed states. A local agreement (JWT status `"local"`) counts as "signed" for plain Smart Detection. Face and LPR need an "Ironclad-signed" agreement (status is a real contract version, not `"local"`). The backend enforces that in at least five places. The NVR PATCH handler (919514) throws "Can't enable AI features without signed Ironclad agreement" if `faceRecognition` or `licensePlateRecognition` is set while the status is `"local"`. A side effect (570580), run on every `agreements.check`, resets both flags to false while the status is `"local"`. Without FE-D, the stock toggle would send both as `true` and the save would fail with a 400 (inferred from the code). Face/LPR are not gated on Remote Access in the backend, and not on a license. They are gated on (1) an Ironclad-signed status, (2) hardware: an AI Key (aiprocessor), an AI Port, or a camera with native face/LPR types, and (3) per-camera/AI-key feature flags. A console with no ui.com account might get a real Ironclad signature if the owner has an email and the console can reach the Ironclad host. That path is untested. Offering face/LPR through a local patch means patching about five backend gates and faking a status that stock Protect deliberately treats as "not enough", for features that also need hardware RTR-01 may not have. Recommendation: keep them off (see end).

## Evidence table

V = verified in code. I = inferred. D = doc/web (secondary).

| # | Claim | Evidence | Status |
|---|---|---|---|
| 1 | Status `"local"` is a first-class value: set when Ironclad has no record but the NVR is AGREED. | 674866 `checkSmartDetectAgreement`: `status: f?.[m] ?? (g ? "local" : null)` with `g = smartDetectAgreement.status === STATUS.AGREED`. | V |
| 2 | "Signed" and "Ironclad-signed" are separate booleans. | 567366 `getSmartDetectionAgreementStatus`: `{isSigned: !!e.status, isIroncladSigned: t && "local" !== e.status}`. | V |
| 3 | NVR PATCH rejects face/LPR=true under a local agreement. | 919514: `t=!!status, r=status && "local"!==status; if(smartDetection.enable && !t) throw "Can't enable smartDetection without signed agreement"; if((faceRecognition \|\| licensePlateRecognition) && !r) throw "Can't enable AI features without signed Ironclad agreement"`. | V |
| 4 | Side effect forces face/LPR off under a local agreement. | 570580 `disableRecognitionsIfNoIroncladAgreement`: if `status && status!=="local"` it only marks `isFaceRecognitionModalShown`; otherwise `nvr.updateAndSave({smartDetection:{faceRecognition:false,licensePlateRecognition:false}})`. Registered in 455538 `sideEffects`; run by `checkAgreements` (443561) after every check. | V |
| 5 | Camera smart-detect PATCH rejects FACE/LPR object types under a local agreement. | 866538 `validateSmartDetectRequest`: `l = d && "local"!==c.status; if(!l && (types include FACE or LICENSEPLATE)) throw "The Ironclad contract is not signed"`. It also requires the NVR flags `smartDetection.faceRecognition` / `licensePlateRecognition` to be true. | V |
| 6 | LPR-dedicated cameras only offer plates with a non-local status. | 69465 `x`: for `UVC_AI_LPR` / `UVC_AI_PRO_LPR`, `objectTypes = lpr && status && "local"!==status ? [VEHICLE, LICENSEPLATE] : [VEHICLE]`. | V |
| 7 | Access face unlock needs non-local too. | 339641 (access-method validation, "The Ironclad contract is not signed"); 183067 and 567366 `h(...)` filter `FACE` out of access methods when not Ironclad-signed. | V |
| 8 | Remote Access is not checked by the backend for face/LPR. The only `isRemoteAccessEnabled` uses are video evidence and video signing. | grep of `isRemoteAccessEnabled` (5 hits: 219672, 232499, 697698, 919514 video signing). The gate is FE only (`!s` in `x`). | V |
| 9 | The "face recognition agreement" is the same contract accepted again under a second signer id. | 215423 `postAcceptance`: type `faceRecognition` maps to the smartDetection contract/group key for `sendAcceptance`. 375960 `getUniqueDeviceId`: signer is `email_deviceId` (smartDetection) or `email_deviceId_faceRecognition`. Both write the same JWT `{status: vid}`. | V |
| 10 | The real acceptance needs an owner email and a call to the Ironclad host. Remote Access is not checked. | 375960 `getUniqueDeviceId` returns an Error if `owner.email` is empty. `sendAcceptance` POSTs to `config.ironclad.host/send`, 60 s timeout. The host value is in config, not in `service.js`. | V (host value not seen) |
| 11 | Our local branch only accepts type `smartDetection`, so the FE face flow still goes to Ironclad. | PLAN.md / `tools/patch.py` backend branch; FE flow `B` posts `"faceRecognition"` (FE module 46904, Smart Detection component `t3b`). | V |
| 12 | Face/LPR inference is not on the console. It runs on cameras or AI processors; the console receives results. | 122669 `devices.ds` routes `FACE_RECOGNITION` / `VEHICLE_RECOGNITION` messages; 972037/653287 only publish `automationManager.dsRecognition.face/vehicle`; 603364 builds events from a group id. 288811 sends `changeAiInferAgentSettings {enableFaceRecognize, enableLprRecognize}` to the device. | V |
| 13 | Non-native face/LPR needs an AI processor (AI Key family). | 676831: `isFaceDetectionSupportedViaAiprocessor` / `isLprDetectionSupportedViaAiprocessor` = listed G4/G5/Doorbell Lite types, not `isPairedWithAiPort`. 361735 `getAiprocessorOnlyDetectionTypes` uses aiprocessors with `featureFlags.supportFaceRecognition/LicensePlateRecognition.enabled`. 352611 logs "Extended AI detection types ... via AI Key". 643837 `getInfo` sets those flags true on any adopted AI processor. 687133 lists types `UP-AI-KEY`, `-G2`, `-Core`, `-Lite`, `-Endpoint`. | V |
| 14 | Console forwards raw tracks to the AI Feature Console only when an AI processor is connected and has face/LPR/RAM enabled, and only from a local address. | 861142 `aiFeatureConsoleMiddleware`: `isLocalAddress` check; `u()` requires `e.isConnected && (... faceRecognitionSettings.enabled \|\| licensePlateRecognitionSettings.enabled ...)`; event `needAI` from the two checkers. | V |
| 15 | Cameras with native face/LPR (AI series, G6, AI LPR) need no AI Key; the CGF has no inference hardware. | `featureFlags.smartDetectTypes` includes `face`/`licensePlate` from camera firmware (546416 maps the camera's `smartDetect` list). The CGF's own capabilities are not visible in `service.js`. | I |
| 16 | `isPairedWithAiPort` cameras are excluded from the AI Key path. They use AI Port processing. | 676831, 361735 (`if (t.isPairedWithAiPort) return []`); FE `t5R`. | V |
| 17 | Per-feature AI settings (`aiFeatureSettings.faceRecognitionSettings` / `licensePlateRecognitionSettings`) are not agreement-gated, but they are dropped if the NVR flag is false. | 856124/754111 normalize only. 133160 removes FACE/LICENSEPLATE from cameras when `nvr.smartDetection[face\|lpr]` is false. | V |
| 18 | `ai-post-processor/status` is background training ("N/M cameras trained"), not face/LPR. It is proxied by UniFi OS and is not in `service.js`. | FE `t3C`: `fetch("/proxy/protect/api/ai-post-processor/status")`, 403/404 ignored. 0 hits for it in the backend. | V |
| 19 | FE: face row is rendered only if `(n \|\| l) && D`. `n` = any adopted camera with `smartDetectTypes` containing `"face"` (`aF.et`, `al` in FE module 21446). `l` = any available AI processor on this NVR (`aF.eL` = `eb`, over `entities.aiprocessors`). `D` = Smart Detection toggle on in the form. | FE module 46904 `t3b`: `M=(n\|\|l)&&D`; FE 21446 selectors. | V |
| 20 | FE: LPR row is rendered only if `(i \|\| l) && D`; `i` = any camera with `"licensePlate"` (`aF.if`, `ao`). Its `isDisabled` is the same `x` as the main toggle. | `t3b` last element; 21446. | V |
| 21 | FE `x` disables everything unless owner and Remote Access (stock) and (terms accepted or contract link plus `navigator.onLine`). `k` = face off and terms not accepted: shows a legal popover then flow `B`. `P` = any camera with `hubMac` and face on: shows "Disable Face Recognition?" (Access face unlock needs it). `L = !x && !k && !P`: plain toggle. | `t3b`; strings `SETTINGS_FACE_RECOGNITION_TOOLTIP`, `INLINE_DIALOG_DISABLE_FACE_RECOGNITION_BODY`. | V |
| 22 | With a local agreement the UI sees terms as not accepted (`termsAccepted = status === actualVersion`), so `N` and `k` are true whenever face is off. The face row would show the face-terms popover (flow `B`), which goes to Ironclad, not our local branch. | FE 86848 `em`; `t3b`. | V (reasoning I) |
| 23 | AI Key policy cards ("Face ID for Legacy Cameras", "LPR for Legacy Cameras") come from `/proxy/protect/api/ai-policies` and need `aiFeatureFlag.supportFaceRecognition/LicensePlateRecognition.enabled`, which only AI processors set. The whole grid is greyed unless Smart Detection is on and an AI processor is available. | FE `t5T`, `t5w`, `t3N` (`u = d && a`, `a = aF.eL`). Strings: "Enable face recognition on G4/G5 cameras and upgrade face recognition sensitivity on AI/G6 cameras." | V |
| 24 | Ryan's post does not explain why they are off. It says restrictions "remain intact" and to leave them off; the local path covers only plain Smart Detection and audio. | https://ryanhaines.com/blog/unifi-local-smart-detection (fetched). | D |
| 25 | Docs: AI Key adds face and plate recognition to G4/G5 cameras; AI Port is needed for real-time face/LPR on G4/G5; 360 models are excluded; AI/G6 cameras and the AI Dome do it on-device; Access License Plate Unlock requires Smart Detection and LPR enabled under Legal Permissions. | Search snippets of https://help.ui.com/hc/en-us/articles/360058867233, .../29221435686039, .../29457139215511, .../23903814413335; https://www.storagereview.com/news/ubiquiti-introduces-ai-key-for-enhanced-smart-detection. Help center pages returned 403 to fetch, so these are search-snippet level only. | D (weak) |

## Questions in the brief

(a) He did not need them: partly true, but incomplete. (b) They need something a local patch cannot supply: partly. Hardware (AI Key/AI Port/native cameras) and an Ironclad-signed status. There is no separate subscription or license in the code. (c) They already work after the base agreement: no. Backend rejects and resets them (rows 3, 4, 5). (d) Other: FE-D is functionally necessary, not only cautious, because stock FE sends `faceRecognition:true` and `licensePlateRecognition:true` when Smart Detection is switched on, and the backend rejects that under `"local"`.

Not found: any licence/subscription check, any Remote Access check in the backend, or any cloud call at event time. Recognition groups (face groups, known/unknown) are handled from device messages; I did not trace any cloud dependency. The Ironclad `/retrieve` check re-runs only when the stored JWT fails to verify (674866), and with status `"local"` it falls back to local.

## What a local patch would need to change to offer them

All anchors are in 7.3.74 `service.js`; line positions would be re-found with unique-match asserts like `patch.py` does.

1. 919514 (NVR PATCH): redefine `r` so a local agreement passes. Anchor: `r=e.smartDetectAgreement.status&&"local"!==e.smartDetectAgreement.status;`.
2. 570580 `disableRecognitionsIfNoIroncladAgreement`: change `if(n&&"local"!==n)` to `if(n)`. Without this, every `agreements.check` (including after our own `postAcceptance`) resets the flags.
3. 866538 `validateSmartDetectRequest`: `l=d&&"local"!==c.status` to `l=d`.
4. 69465 `x`: drop `&&"local"!==o.status` (only matters for AI LPR / AI Pro LPR cameras).
5. 339641, 183067, 567366 (Access face unlock): only if Access face unlock is wanted; otherwise leave.
6. FE-D: revert to `faceRecognition:!0,licensePlateRecognition:!0` (and decide the toggle behaviour with `t3b` `k`/`N`, which assume a real face-terms flow `B`).
7. Optionally extend our local `postAcceptance` branch to type `faceRecognition`.

Risks:
- This reclassifies a "local" agreement as equivalent to the Ironclad-signed one. Stock Protect deliberately distinguishes them, so Ubiquiti can tighten it at any update, and each update changes anchors.
- Face recognition is biometric processing. The UI only makes the owner click a terms link; the second acceptance is the contract record for it. Faking that locally removes the evidence trail of that acceptance (the agreement is stored only as a JWT signed with the device id).
- A broader patch means more places that can silently revert or conflict (side effects run on every check), and more to test with no hardware.
- Hardware: the CGF does not do inference. Without an AI Key/AI Port or native-capable cameras, the toggles are not even rendered (rows 19, 20), so patching would not show anything.

Cheaper alternative worth testing first (not done, needs device access): the stock face flow `B` posts to Ironclad directly. If the owner account has an email, and the console can reach the Ironclad host, it may produce a real non-local status without any of the backend patches. FE-A would let it be clicked with Remote Access off. That is still sending an acceptance to a third-party service on the user's behalf; it should be a deliberate choice by the user.

## Legal and privacy considerations (not legal advice)

- The UI treats face recognition as a separate consent step (`SETTINGS_FACE_RECOGNITION_TOOLTIP` links to terms; separate signer id `..._faceRecognition`; `isFaceRecognitionModalShown` intro modal).
- Biometric laws can apply to faceprints and to employees, visitors or customers: for example Illinois BIPA (written notice, written release, retention policy), Texas CUBI, Washington's biometric law, GDPR special-category data and EU AI Act limits on some biometric uses. LPR has its own rules in some jurisdictions (retention, signage, data-sharing).
- Even for a home or single-site owner, the terms accepted via Ironclad are Ubiquiti's contract. A patch that records acceptance locally does not change who is bound or what the user is responsible for. Ask counsel if used where others are recorded.

## Recommendation

Keep face recognition and LPR off. Do not widen the patch. Specifically:
1. Keep FE-D as it is. Note in PLAN.md that it is required (backend rejects face/LPR under `"local"`), not just a policy choice.
2. If the user later wants them, first find out on the device: the camera models and their `featureFlags.smartDetectTypes`, whether an AI Key/Port is adopted, whether the owner has an email, and whether Ironclad is reachable. If native face/LPR cameras or an AI Key exist, test the stock face flow with FE-A before writing any backend patch.
3. Only if that fails, and the user explicitly accepts the legal and update risks, consider patches 1 to 4 above as a separate, optional build.

## Only confirmable on RTR-01

- Camera models, firmware, and their `smartDetectTypes` (and whether any AI Key/AI Port is adopted).
- Whether the owner account has an email and the console can reach the Ironclad host; the `ironclad.host` value (in config, not in `service.js`).
- Whether the installed UI actually renders the face/LPR rows (needs `n`/`i`/`l` true).
- What `ai-post-processor` does on this console (not in `service.js`).
- The current official help-center requirements (pages blocked to automated fetch; table rows 25 are search-snippet level).

## Addendum (2026-12-15): what a cloud-signed agreement needs afterwards (verified in stock 7.3.74 code)

- **When the stock path signs, it needs:** an owner **email** (a ui.com identity; `getUniqueDeviceId` in 375960 returns an Error without one, and `postAcceptance` then returns 400), and Ironclad reachable over the internet. The backend never checks Remote Access. Only the UI greys the checkbox (`x=…||!s`).
- **What gets stored:** `agreements.smartDetectAgreement.data` = a JWT `{status:<contract vid>}` signed with the NVR's `deviceId` (`jwtSignAsync` = `jsonwebtoken.sign`, **no `expiresIn`**). `status` is computed by verifying that JWT locally (model in the 759760 area, `computed status`).
- **Afterwards:** `checkSmartDetectAgreement` (674866) only contacts Ironclad if the local JWT **fails to verify**. The periodic `checkAgreements` (443561) runs only while the owner has an email. Nothing in the agreement code reacts to Remote Access. `onNvrUpdated` and `onUserUpdated` only restart the check, and that check passes on a valid JWT.
- **Face/LPR stay allowed** while `status && status !== "local"`. They are reset to off by `disableRecognitionsIfNoIroncladAgreement` (570580) only if the status is empty or `"local"`.
- **Things that would break a cloud-signed agreement:** a different NVR `deviceId` (restoring to replacement hardware), which makes the JWT fail, re-checks with the cloud, and turns everything off if that fails; declining in the UI; data reset. A contract version bump in a later Protect release makes the UI show it as "not accepted" (`termsAccepted = status === actualVersion`). The backend gate still passes on the old vid, but the UI may ask again.
- **Not verified:** whether removing the ui.com account from the console afterwards has UniFi OS side effects outside Protect. Runtime face/LPR on RTR-01 also depends on cameras or an AI Key that support it.

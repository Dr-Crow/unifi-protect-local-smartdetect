#!/usr/bin/env python3
"""Patch stock UniFi Protect 7.3.74 to allow local acceptance of the Smart Detection
agreement with no ui.com account and Remote Access off.

Usage: python3 -I patch.py <service.js> <swai-7.3.31.js> <out dir> [--profile full|base]

Profiles:
  full (default) - also unlocks Face Recognition and License Plate Recognition locally.
                   The local branch stores the real contract version in the agreement
                   JWT (exactly what the ui.com path stores), so every "is this
                   Ironclad-signed?" gate passes without editing any vendor gate code.
                   Face/LPR still require camera hardware that supports them.
  base           - Smart Detection only; face and LPR are forced off (status "local").

Refuses unless both inputs match the known stock SHA-256 values. Every edit must find its
anchor exactly once and its result must then occur exactly once (all-or-nothing).

This edits software on a console you own, for local use. Face recognition is biometric
processing; recording consent is the operator's responsibility (e.g. BIPA and similar laws).
"""
import hashlib
import os
import sys

STOCK = {
    "service.js": "5e843ae59c7ad921666364e693a288694ed5deb2077b06bc5508874c7484c9d0",
    "swai-7.3.31.js": "c0dcd25e21476525a387639a04fce76ed6e3fa6ee4952850489e8b495d37aea3",
}

# Backend anchor (module 215423, agreementController.postAcceptance). Scope:
#   e=request t=store m=type u=cid p=vid c=logger
#   s=ironclad helpers  o=STATUS enum  n=jwt helpers  i=publish
BE_ANCHOR = (
    "if(!m||!(m in s.IRONCLAD_TYPES))return{status:400};"
    "const g=(0,s.getUniqueDeviceId)(t,m);"
)

# full: sign the real contract version (p) like the ui.com path, and accept the
# faceRecognition type by mapping it to the smartDetection agreement (same as stock).
BE_LOCAL_FULL = (
    "if(!0===e.body.localAgreement){"
    "const L=t.nvr;if(!L)return{status:500};"
    "const A=L.agreements.smartDetectAgreement,"
    "T=m===s.IRONCLAD_TYPES.faceRecognition?s.IRONCLAD_TYPES.smartDetection:m;"
    "if(L.isRemoteAccessEnabled"
    "||T!==s.IRONCLAD_TYPES.smartDetection"
    "||e.body.status!==s.ET_STATUS.agreed"
    "||!A||u!==A.actualContract||p!==A.actualVersion)"
    "return c.warn(\"Rejected local Smart Detection agreement\"),{status:400};"
    "try{"
    "const U=await(0,n.jwtSignAsync)({data:{status:p},secret:(0,s.getNvrDeviceId)(t)});"
    "L.update({smartDetectAgreement:{lastUpdateAt:Date.now(),status:o.STATUS.AGREED}}),"
    "A.data=null!=U?U:null,"
    "L.dirtyAttributes.push(\"agreements\"),"
    "await L.save(),"
    "c.info(\"Saved local Smart Detection agreement (features enabled) with Remote Access disabled\")"
    "}catch(e){return c.error(\"Failed to save local Smart Detection agreement\",e),{status:500}}"
    "return await(0,i.publish)(\"agreements.check\"),{status:200,data:{status:p}}"
    "}"
)

# base: store the "local" marker; Ubiquiti's gates keep face/LPR off under it.
BE_LOCAL_BASE = (
    "if(!0===e.body.localAgreement){"
    "const L=t.nvr;if(!L)return{status:500};"
    "const A=L.agreements.smartDetectAgreement;"
    "if(L.isRemoteAccessEnabled"
    "||m!==s.IRONCLAD_TYPES.smartDetection"
    "||e.body.status!==s.ET_STATUS.agreed"
    "||!A||u!==A.actualContract||p!==A.actualVersion)"
    "return c.warn(\"Rejected local Smart Detection agreement\"),{status:400};"
    "try{"
    "const U=await(0,n.jwtSignAsync)({data:{status:\"local\"},secret:(0,s.getNvrDeviceId)(t)});"
    "L.update({smartDetectAgreement:{lastUpdateAt:Date.now(),status:o.STATUS.AGREED}}),"
    "A.data=null!=U?U:null,"
    "L.dirtyAttributes.push(\"agreements\"),"
    "await L.save(),"
    "c.info(\"Saved local Smart Detection agreement with Remote Access disabled\")"
    "}catch(e){return c.error(\"Failed to save local Smart Detection agreement\",e),{status:500}}"
    "return await(0,i.publish)(\"agreements.check\"),{status:200,data:{status:\"local\"}}"
    "}"
)

# Frontend edits shared by both profiles.
FE_COMMON = [
    # A: Smart Detection checkbox not disabled merely because Remote Access is off (s).
    ("FE-A",
     "x=!T&&!w||!r?.isOwner||!s,N=",
     "x=!T&&!w||!r?.isOwner,N="),
    # B: API client can request a local agreement (optional 5th arg).
    ("FE-B",
     'setAgreement(e,a,r,n){let i=this.buildUrl("/ironclad/sendAcceptance");'
     'return this.fetch(i,{body:{cid:e,vid:a,status:r,type:n},method:"POST"})}',
     'setAgreement(e,a,r,n,l=!1){let i=this.buildUrl("/ironclad/sendAcceptance");'
     'return this.fetch(i,{body:l?{cid:e,vid:a,status:r,type:n,localAgreement:!0}'
     ':{cid:e,vid:a,status:r,type:n},method:"POST"})}'),
    # C: main save path requests a local agreement when Remote Access is off.
    ("FE-C",
     'await e?.api.setAgreement(n.actualContract,n.actualVersion,"agreed")',
     'await e?.api.setAgreement(n.actualContract,n.actualVersion,"agreed",void 0,!e?.isRemoteAccessEnabled)'),
]

# full: the face sub-control also requests a local agreement when Remote Access is off (s).
FE_FACE = [
    ("FE-E",
     'await a?.api.setAgreement(I.actualContract,I.actualVersion,"agreed","faceRecognition")',
     'await a?.api.setAgreement(I.actualContract,I.actualVersion,"agreed","faceRecognition",!s)'),
]

# base: enabling Smart Detection does NOT switch face/LPR on (force them to the RA flag s).
FE_FORCE_OFF = [
    ("FE-D",
     'p("nvr.smartDetection",{enable:!0,faceRecognition:!0,licensePlateRecognition:!0,precision:"auto"},{shouldDirty:!0})',
     'p("nvr.smartDetection",{enable:!0,faceRecognition:s,licensePlateRecognition:s,precision:"auto"},{shouldDirty:!0})'),
]


def edits_for(profile):
    if profile == "full":
        return [("BE", BE_ANCHOR, BE_ANCHOR + BE_LOCAL_FULL)], FE_COMMON + FE_FACE
    if profile == "base":
        return [("BE", BE_ANCHOR, BE_ANCHOR + BE_LOCAL_BASE)], FE_COMMON + FE_FORCE_OFF
    sys.exit(f"unknown profile {profile!r}")


def sha256(b):
    return hashlib.sha256(b).hexdigest()


class PatchError(ValueError):
    pass


def apply(name, data, edits, verbose=True):
    for label, old, new in edits:
        if new in data:
            raise PatchError(f"{name}: {label}: replacement already present")
        if data.count(old) != 1:
            raise PatchError(f"{name}: {label}: anchor found {data.count(old)} times, expected 1")
        data = data.replace(old, new, 1)
        if data.count(new) != 1:
            raise PatchError(f"{name}: {label}: replacement occurs {data.count(new)} times after edit")
        if verbose:
            print(f"  {label}: ok ({len(new) - len(old):+d} bytes)")
    return data


def main():
    argv = sys.argv[1:]
    profile = "full"
    if "--profile" in argv:
        k = argv.index("--profile")
        profile = argv[k + 1] if k + 1 < len(argv) else ""
        del argv[k:k + 2]
    args = [a for a in argv if not a.startswith("--")]
    if len(args) != 3:
        sys.exit(__doc__)
    be_path, fe_path, out = args
    be_edits, fe_edits = edits_for(profile)
    os.makedirs(out, exist_ok=True)
    print(f"profile: {profile}")
    for path, key, edits in ((be_path, "service.js", be_edits), (fe_path, "swai-7.3.31.js", fe_edits)):
        raw = open(path, "rb").read()
        if sha256(raw) != STOCK[key]:
            sys.exit(f"{path}: SHA-256 {sha256(raw)} is not stock {key}; refusing")
        print(f"{key}: stock hash ok")
        try:
            patched = apply(key, raw.decode("utf-8"), edits).encode("utf-8")
        except PatchError as e:
            sys.exit(str(e))
        dst = os.path.join(out, key)
        with open(dst, "wb") as f:
            f.write(patched)
        print(f"  wrote {dst} sha256={sha256(patched)}")


if __name__ == "__main__":
    main()

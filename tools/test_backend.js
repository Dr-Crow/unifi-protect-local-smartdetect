// Smoke-test agreementController.postAcceptance from a (patched or stock) service.js.
// Usage: node test_backend.js <service.js> [--expect-stock]
// Extracts only webpack module 215423's source text and runs it with stub dependencies;
// nothing else from service.js is executed.
"use strict";
const fs = require("fs");
const assert = require("assert");

const [, , file, flag] = process.argv;
const expectStock = flag === "--expect-stock";
const src = fs.readFileSync(file, "utf8");

const start = src.indexOf('215423(e,t,r){"use strict";');
assert(start > 0, "module 215423 not found");
const bodyStart = src.indexOf("{", start) + 1;
const end = src.indexOf("},215920(e,t,r){", bodyStart);
assert(end > bodyStart, "end of module 215423 not found");
const body = src.slice(bodyStart, end);
assert(body.includes("t.agreementController="), "unexpected module contents");

function load(env) {
  const STATUS = { PENDING: "pending", AGREED: "agreed", DECLINED: "declined" };
  const mods = {
    759760: { STATUS },
    376995: { publish: async (topic) => env.published.push(topic) },
    248543: {
      getLogger: () => ({
        info: (...a) => env.logs.push(["info", a[0]]),
        warn: (...a) => env.logs.push(["warn", a[0]]),
        error: (...a) => env.logs.push(["error", a[0]]),
        critical: (...a) => env.logs.push(["critical", a[0]]),
      }),
    },
    564403: { jwtSignAsync: async ({ data, secret }) => `JWT(${JSON.stringify(data)};${secret})` },
    375960: {
      IRONCLAD_TYPES: { smartDetection: "smartDetection", faceRecognition: "faceRecognition", aiReporting: "aiReporting" },
      ET_STATUS: { displayed: "displayed", updated: "updated", agreed: "agreed", visited: "visited", sent: "sent", disagreed: "disagreed" },
      getUniqueDeviceId: () => (env.noOwner ? new Error("no owner email") : "owner@example.test_nvr1"),
      getNvrDeviceId: (store) => store.nvr.deviceId,
      sendAcceptance: async (...args) => {
        env.cloudCalls.push(args);
        return { statusCode: 200, body: { json: async () => ({ ok: true }) } };
      },
      retrieveContractsSignedBySigner: async () => ({}),
    },
  };
  const m = { exports: {} };
  const req = (id) => {
    assert(id in mods, `unstubbed require ${id}`);
    return mods[id];
  };
  new Function("e", "t", "r", body)(m, m.exports, req);
  return { ctrl: m.exports.agreementController, STATUS };
}

function makeEnv(over = {}) {
  const env = { logs: [], published: [], cloudCalls: [], saves: 0, noOwner: false, ...over };
  const nvr = {
    deviceId: "nvr1",
    isRemoteAccessEnabled: over.remote ?? false,
    smartDetectAgreement: { status: "pending" },
    agreements: { smartDetectAgreement: { actualContract: "CID1", actualVersion: "VID1", data: null } },
    dirtyAttributes: [],
    update(p) { Object.assign(this.smartDetectAgreement, p.smartDetectAgreement); },
    async save() { env.saves++; },
  };
  env.store = { nvr };
  return env;
}

const owner = { user: { isOwner: true } };
const req = (body) => ({ ...owner, body });
const good = { cid: "CID1", vid: "VID1", status: "agreed", localAgreement: true };

const cases = [];
const test = (name, fn) => cases.push([name, fn]);

// "full" stores the real vid in the JWT and accepts the faceRecognition type;
// "base" stores "local" and accepts only smartDetection. Detect from the module text.
const isFull = body.includes("features enabled");
const localStatus = isFull ? "VID1" : "local";

if (!expectStock) {
  test(`local (${isFull ? "full" : "base"}): saves AGREED + JWT(status=${localStatus}), no cloud call, publishes check`, async () => {
    const env = makeEnv(); const { ctrl } = load(env);
    const res = await ctrl.postAcceptance(req(good), env.store);
    assert.deepStrictEqual(res, { status: 200, data: { status: localStatus } });
    const nvr = env.store.nvr;
    assert.strictEqual(nvr.smartDetectAgreement.status, "agreed");
    assert.strictEqual(nvr.agreements.smartDetectAgreement.data, `JWT({"status":"${localStatus}"};nvr1)`);
    assert.deepStrictEqual(nvr.dirtyAttributes, ["agreements"]);
    assert.strictEqual(env.saves, 1);
    assert.strictEqual(env.cloudCalls.length, 0);
    assert.deepStrictEqual(env.published, ["agreements.check"]);
    assert(env.logs.some(([l, m]) => l === "info" && /Saved local Smart Detection agreement/.test(m)));
  });
  if (isFull) {
    test("local (full): JWT status equals the cloud-signed shape (gates will read it as signed)", async () => {
      const env = makeEnv(); const { ctrl } = load(env);
      await ctrl.postAcceptance(req(good), env.store);
      // Cloud path stores JWT({"status":"VID1"};nvr1) too — identical, so "local"!==status is false everywhere.
      assert.strictEqual(env.store.nvr.agreements.smartDetectAgreement.data, 'JWT({"status":"VID1"};nvr1)');
    });
    test("local (full): accepts faceRecognition type (mapped to smartDetection)", async () => {
      const env = makeEnv(); const { ctrl } = load(env);
      const res = await ctrl.postAcceptance(req({ ...good, type: "faceRecognition" }), env.store);
      assert.strictEqual(res.status, 200);
      assert.strictEqual(env.cloudCalls.length, 0);
      assert.strictEqual(env.store.nvr.smartDetectAgreement.status, "agreed");
    });
  } else {
    test("local (base): rejects faceRecognition type", async () => {
      const env = makeEnv(); const { ctrl } = load(env);
      const res = await ctrl.postAcceptance(req({ ...good, type: "faceRecognition" }), env.store);
      assert.strictEqual(res.status, 400);
      assert.strictEqual(env.saves, 0);
    });
  }
  test("local: works with no owner email (no ui.com identity)", async () => {
    const env = makeEnv({ noOwner: true }); const { ctrl } = load(env);
    const res = await ctrl.postAcceptance(req(good), env.store);
    assert.strictEqual(res.status, 200);
    assert.strictEqual(env.cloudCalls.length, 0);
  });
  const rejects = [
    ["remote access on", {}, { remote: true }],
    ["wrong type aiReporting", { type: "aiReporting" }, {}],
    ["status disagreed", { status: "disagreed" }, {}],
    ["wrong cid", { cid: "X" }, {}],
    ["wrong vid", { vid: "X" }, {}],
  ];
  for (const [name, over, envOver] of rejects) {
    test(`local: rejects ${name}`, async () => {
      const env = makeEnv(envOver); const { ctrl } = load(env);
      const res = await ctrl.postAcceptance(req({ ...good, ...over }), env.store);
      assert.strictEqual(res.status, 400);
      assert.strictEqual(env.saves, 0);
      assert.strictEqual(env.cloudCalls.length, 0);
      assert.strictEqual(env.store.nvr.smartDetectAgreement.status, "pending");
    });
  }
  test("local: localAgreement must be literally true", async () => {
    const env = makeEnv(); const { ctrl } = load(env);
    await ctrl.postAcceptance(req({ ...good, localAgreement: "true" }), env.store);
    assert.strictEqual(env.cloudCalls.length, 1, "string 'true' should take the stock cloud path");
  });
}

test("stock path: no localAgreement still calls the cloud", async () => {
  const env = makeEnv(); const { ctrl } = load(env);
  const { localAgreement, ...body } = good;
  const res = await ctrl.postAcceptance(req(body), env.store);
  assert.strictEqual(res.status, 200);
  assert.strictEqual(env.cloudCalls.length, 1);
  assert.strictEqual(env.store.nvr.agreements.smartDetectAgreement.data, 'JWT({"status":"VID1"};nvr1)');
});
test("stock path: non-owner gets 403", async () => {
  const env = makeEnv(); const { ctrl } = load(env);
  const res = await ctrl.postAcceptance({ user: { isOwner: false }, body: good }, env.store);
  assert.deepStrictEqual(res, { status: 403 });
});

(async () => {
  let fail = 0;
  for (const [name, fn] of cases) {
    try { await fn(); console.log(`ok   ${name}`); }
    catch (e) { fail++; console.log(`FAIL ${name}\n     ${e.message}`); }
  }
  console.log(`${cases.length - fail}/${cases.length} passed (${file})`);
  process.exit(fail ? 1 : 0);
})();

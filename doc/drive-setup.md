# Setting up Google Drive backup

Cashi Flow backs up to the signed-in user's own Google Drive. Nothing about
that is written into the app: no account, no key, and the OAuth client id is
supplied at build time. This is what has to exist on the Google side before it
works, and which parts can be scripted.

## What gcloud can and cannot do

| Step | gcloud? |
| --- | --- |
| Enable the Drive API | **Yes** |
| Create the project | **Yes** |
| OAuth consent screen | No |
| Android OAuth client (package + SHA-1) | No |
| Web OAuth client (the `serverClientId`) | No |

The only OAuth-client surface gcloud ever had was `gcloud alpha iap
oauth-clients`, which was for Identity-Aware Proxy, said in its own help that
it "cannot be used as a generic management API for all OAuth clients in your
project", and was permanently shut down on 19 March 2026. There is no
replacement. The two client ids are Console work.

## 1. Authenticate and pick a project

```bash
gcloud auth login
gcloud projects create cashi-flow-app --name="Cashi Flow"   # or use an existing one
gcloud config set project cashi-flow-app
gcloud services enable drive.googleapis.com
```

## 2. OAuth consent screen

Console → APIs & Services → OAuth consent screen.

* User type **External**.
* Add the scope `https://www.googleapis.com/auth/drive.file` — and only that
  one. It is **non-sensitive**, so publishing does not wait on a Google
  security assessment. Asking for full `drive` or `drive.readonly` instead
  would mean a verification review that takes weeks and an annual security
  questionnaire, in exchange for access the app does not want.
* While the screen is in **Testing**, only accounts listed as test users can
  sign in. Add the account you intend to test with.

## 3. The two client ids

Console → APIs & Services → Credentials → Create credentials → OAuth client ID.

**Android client.** Package name `com.weberq.cashiflow`, plus a SHA-1. Create
one entry per certificate that will ever sign the app:

| Which | Where it comes from |
| --- | --- |
| Debug | `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android` |
| Upload | `keytool -list -v -keystore <upload-keystore.jks> -alias upload` |
| Play app signing | Play Console → Setup → App integrity → App signing key certificate |

The third one is the one that gets missed. With Play App Signing, Google
re-signs the app before it reaches users, so **the build your users install is
not signed by the upload key**. Register only the upload fingerprint and
sign-in works on your bench, in internal testing, and for nobody in production.

**Web client.** Its client id is the `serverClientId`. google_sign_in 7.x
requires one on Android even though no server is involved — it is what the
returned identity token is addressed to.

## 4. Build with it

```bash
flutter build apk --release \
  --dart-define=GOOGLE_SERVER_CLIENT_ID=<web client id>.apps.googleusercontent.com
```

A client id is not a secret — every app that uses one ships it — but it is
configuration, it differs for whoever builds this, and it does not belong in
the repository. Without it the Drive screen says Drive has not been set up,
rather than failing at the sign-in prompt.

## If sign-in fails

* **"This build is not registered with Google"** — the certificate signing the
  build has no Android client id. Check which key actually signed it:
  `apksigner verify --print-certs <apk>`.
* **Sign-in works, Drive calls fail** — the Drive API is not enabled on the
  project the client ids belong to.
* **Only some accounts can sign in** — the consent screen is still in Testing,
  and the others are not test users.

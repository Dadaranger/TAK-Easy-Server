# Draft issue for OpenTAKServer: CSRF protection on session-cookie API calls

Ready to file at https://github.com/brian7704/OpenTAKServer/issues once reviewed. It reports a question, not a confirmed vulnerability.

---

**Title:** Question: is the web API protected against cross-site request forgery when signed in with a session cookie?

**Body:**

While reviewing an installer that bundles OpenTAKServer 1.8.4, we noticed these defaults in `opentakserver/defaultconfig.py`:

```python
WTF_CSRF_ENABLED = False
WTF_CSRF_CHECK_DEFAULT = False
SECURITY_CSRF_IGNORE_UNAUTH_ENDPOINTS = True
SECURITY_CSRF_PROTECT_MECHANISMS = ["session", "basic"]
```

The web UI signs in with a session cookie. We could not tell from the code alone whether Flask-Security still enforces a CSRF token on state-changing API calls (for example `POST /api/user/add`) when `WTF_CSRF_ENABLED` is `False`. If it does not, a page on another site that an administrator visits while signed in could make those calls.

We have not tried to exploit this. As a local mitigation we set `SESSION_COOKIE_SAMESITE` and `REMEMBER_COOKIE_SAMESITE` to `Strict`, and both cookies to `Secure`, in `config.yml`; we are still checking that the web UI works normally with them.

Could you confirm whether CSRF is enforced for session-authenticated API calls, and if not, consider enabling it or defaulting the cookies to SameSite=Strict?

Thank you for OpenTAKServer.

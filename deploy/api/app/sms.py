"""Aliyun PNVS (dypnsapi) SMS verification provider & offline test stub."""

from __future__ import annotations

import asyncio
import logging
import secrets
from dataclasses import dataclass
from typing import Callable, Protocol

from app.config import Settings

logger = logging.getLogger("vr.api.sms")

SMS_TIMEOUT_SECONDS = 5.0
SMS_VALID_TIME_SECONDS = 300
SMS_CODE_LENGTH = 6
SMS_TEMPLATE_PARAM = '{"code":"##code##","min":"5"}'


@dataclass(frozen=True)
class SmsSendResult:
    ok: bool
    provider_code: str = "OK"
    message: str = ""


@dataclass(frozen=True)
class SmsVerifyResult:
    valid: bool
    provider_code: str = "OK"
    verify_result: str = ""


class SmsProvider(Protocol):
    async def send_code(self, *, phone_digits: str, scene: str, out_id: str) -> SmsSendResult:
        """Send a 6-digit verification SMS for the given scene."""

    async def verify_code(
        self,
        *,
        phone_digits: str,
        code: str,
        scene: str,
        out_id: str | None = None,
    ) -> SmsVerifyResult:
        """Verify a 6-digit SMS code."""


def _template_code_for_scene(cfg: Settings, scene: str) -> str:
    if scene == "login":
        return cfg.aliyun_sms_tpl_login
    if scene in {"bind_old", "bind_new"}:
        return cfg.aliyun_sms_tpl_bind
    return cfg.aliyun_sms_tpl_verify


def parse_pnvs_verify_response(resp: object) -> SmsVerifyResult:
    """Strictly validate Aliyun PNVS CheckSmsVerifyCode response.

    Per Aliyun docs, outer `Code == "OK"` only means the RPC succeeded;
    we MUST verify `Model.VerifyResult == "PASS"`.
    """
    body = getattr(resp, "body", None)
    if body is None:
        return SmsVerifyResult(valid=False, provider_code="EMPTY_BODY", verify_result="")
    code = str(getattr(body, "code", "") or "")
    model = getattr(body, "model", None)
    verify_result = str(getattr(model, "verify_result", "") or "") if model is not None else ""
    is_valid = code == "OK" and model is not None and verify_result == "PASS"
    return SmsVerifyResult(valid=is_valid, provider_code=code, verify_result=verify_result)


class AliyunPnvsSmsProvider:
    """Production Aliyun PNVS SMS verification provider via alibabacloud-dypnsapi20170525."""

    def __init__(self, cfg: Settings, *, timeout_seconds: float = SMS_TIMEOUT_SECONDS) -> None:
        self._cfg = cfg
        self._timeout_seconds = timeout_seconds
        self._client = self._build_client(cfg, timeout_seconds)

    @staticmethod
    def _build_client(cfg: Settings, timeout_seconds: float):
        from alibabacloud_dypnsapi20170525.client import Client
        from alibabacloud_tea_openapi import models as open_api_models

        timeout_ms = max(1000, int(timeout_seconds * 1000))
        config = open_api_models.Config(
            access_key_id=cfg.aliyun_access_key_id,
            access_key_secret=cfg.aliyun_access_key_secret,
            endpoint="dypnsapi.aliyuncs.com",
            connect_timeout=timeout_ms,
            read_timeout=timeout_ms,
        )
        return Client(config)

    def _send_sync(self, *, phone_digits: str, scene: str, out_id: str) -> SmsSendResult:
        from alibabacloud_dypnsapi20170525 import models as dypns_models
        from alibabacloud_tea_openapi.exceptions import ClientException
        from darabonba.runtime import RuntimeOptions

        timeout_ms = max(1000, int(self._timeout_seconds * 1000))
        req = dypns_models.SendSmsVerifyCodeRequest(
            phone_number=phone_digits,
            sign_name=self._cfg.aliyun_sms_sign_name,
            template_code=_template_code_for_scene(self._cfg, scene),
            template_param=SMS_TEMPLATE_PARAM,
            code_length=SMS_CODE_LENGTH,
            code_type=1,
            valid_time=SMS_VALID_TIME_SECONDS,
            interval=60,
            duplicate_policy=1,
            auto_retry=1,
            out_id=out_id,
        )
        runtime = RuntimeOptions(
            connect_timeout=timeout_ms,
            read_timeout=timeout_ms,
        )
        try:
            resp = self._client.send_sms_verify_code_with_options(req, runtime)
        except ClientException as exc:
            err_code = str(getattr(exc, "code", "") or "CLIENT_ERROR")
            logger.warning(
                "Aliyun PNVS send ClientException code=%s status=%s",
                err_code,
                getattr(exc, "status_code", None),
            )
            return SmsSendResult(
                ok=False,
                provider_code=err_code,
                message=str(getattr(exc, "message", "") or ""),
            )
        body = getattr(resp, "body", None)
        code = str(getattr(body, "code", "") or "") if body is not None else "EMPTY_BODY"
        msg = str(getattr(body, "message", "") or "") if body is not None else ""
        return SmsSendResult(ok=(code == "OK"), provider_code=code, message=msg)

    def _verify_sync(
        self,
        *,
        phone_digits: str,
        code: str,
        out_id: str | None = None,
    ) -> SmsVerifyResult:
        from alibabacloud_dypnsapi20170525 import models as dypns_models
        from alibabacloud_tea_openapi.exceptions import ClientException
        from darabonba.runtime import RuntimeOptions

        timeout_ms = max(1000, int(self._timeout_seconds * 1000))
        req = dypns_models.CheckSmsVerifyCodeRequest(
            phone_number=phone_digits,
            verify_code=code,
            out_id=out_id or None,
        )
        runtime = RuntimeOptions(
            connect_timeout=timeout_ms,
            read_timeout=timeout_ms,
        )
        try:
            resp = self._client.check_sms_verify_code_with_options(req, runtime)
        except ClientException as exc:
            err_code = str(getattr(exc, "code", "") or "")
            if err_code in {
                "isv.ValidateFail",
                "isv.CodeExpired",
                "isv.InvalidVerifyCode",
                "isv.MOBILE_NUMBER_ILLEGAL",
            }:
                return SmsVerifyResult(valid=False, provider_code=err_code, verify_result="FAIL")
            logger.warning(
                "Aliyun PNVS verify ClientException code=%s status=%s",
                err_code,
                getattr(exc, "status_code", None),
            )
            raise
        return parse_pnvs_verify_response(resp)

    async def send_code(self, *, phone_digits: str, scene: str, out_id: str) -> SmsSendResult:
        return await asyncio.wait_for(
            asyncio.to_thread(
                self._send_sync,
                phone_digits=phone_digits,
                scene=scene,
                out_id=out_id,
            ),
            timeout=self._timeout_seconds,
        )

    async def verify_code(
        self,
        *,
        phone_digits: str,
        code: str,
        scene: str,
        out_id: str | None = None,
    ) -> SmsVerifyResult:
        _ = scene
        return await asyncio.wait_for(
            asyncio.to_thread(
                self._verify_sync,
                phone_digits=phone_digits,
                code=code,
                out_id=out_id,
            ),
            timeout=self._timeout_seconds,
        )


class DisabledSmsProvider:
    """Fail-closed provider used when VR_SMS_ENABLED=false and no test stub is injected."""

    async def send_code(self, *, phone_digits: str, scene: str, out_id: str) -> SmsSendResult:
        _ = (phone_digits, scene, out_id)
        return SmsSendResult(ok=False, provider_code="SMS_DISABLED", message="SMS disabled")

    async def verify_code(
        self,
        *,
        phone_digits: str,
        code: str,
        scene: str,
        out_id: str | None = None,
    ) -> SmsVerifyResult:
        _ = (phone_digits, code, scene, out_id)
        return SmsVerifyResult(valid=False, provider_code="SMS_DISABLED", verify_result="UNKNOWN")


class StubSmsProvider:
    """In-memory SMS provider for offline pytest suites (NEVER used in production)."""

    def __init__(
        self,
        *,
        time_fn: Callable[[], float] | None = None,
        fixed_code: str | None = None,
        fail_send_code: str | None = None,
        send_delay_seconds: float = 0.0,
    ) -> None:
        self._time_fn = time_fn
        self._fixed_code = fixed_code
        self.fail_send_code = fail_send_code
        self.send_delay_seconds = send_delay_seconds
        self.sent_messages: list[dict[str, str]] = []
        # Keyed by (phone_digits, scene) -> (code, out_id, expires_at)
        self._codes: dict[tuple[str, str], tuple[str, str, float]] = {}

    def _now(self) -> float:
        if self._time_fn is not None:
            return float(self._time_fn())
        import time

        return time.time()

    def last_code_for(self, phone_digits: str, scene: str = "login") -> str | None:
        item = self._codes.get((phone_digits, scene))
        return item[0] if item is not None else None

    async def send_code(self, *, phone_digits: str, scene: str, out_id: str) -> SmsSendResult:
        if self.send_delay_seconds > 0:
            await asyncio.sleep(self.send_delay_seconds)
        if self.fail_send_code is not None:
            return SmsSendResult(
                ok=False,
                provider_code=self.fail_send_code,
                message="Simulated provider failure",
            )
        code = self._fixed_code or f"{secrets.randbelow(1_000_000):06d}"
        self._codes[(phone_digits, scene)] = (
            code,
            out_id,
            self._now() + SMS_VALID_TIME_SECONDS,
        )
        self.sent_messages.append(
            {
                "phone": phone_digits,
                "scene": scene,
                "out_id": out_id,
                "code": code,
            }
        )
        return SmsSendResult(ok=True, provider_code="OK")

    async def verify_code(
        self,
        *,
        phone_digits: str,
        code: str,
        scene: str,
        out_id: str | None = None,
    ) -> SmsVerifyResult:
        item = self._codes.get((phone_digits, scene))
        if item is None:
            return SmsVerifyResult(valid=False, provider_code="OK", verify_result="UNKNOWN")
        expected_code, stored_out_id, expires_at = item
        if self._now() > expires_at:
            self._codes.pop((phone_digits, scene), None)
            return SmsVerifyResult(valid=False, provider_code="OK", verify_result="UNKNOWN")
        if out_id and stored_out_id and out_id != stored_out_id:
            return SmsVerifyResult(valid=False, provider_code="OK", verify_result="UNKNOWN")
        if secrets.compare_digest(code, expected_code):
            # One-time consumption (matches Aliyun PNVS behavior)
            self._codes.pop((phone_digits, scene), None)
            return SmsVerifyResult(valid=True, provider_code="OK", verify_result="PASS")
        return SmsVerifyResult(valid=False, provider_code="OK", verify_result="UNKNOWN")

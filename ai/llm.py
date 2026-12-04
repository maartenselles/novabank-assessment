"""Azure OpenAI wrapper shared by the AI helpers. Use a Standard or Data Zone Standard (EU)
deployment; Global Standard may process data outside the EU. Auth: Entra ID unless an API key is set.

Environment:
  AZURE_OPENAI_ENDPOINT     https://<name>.openai.azure.com/
  AZURE_OPENAI_DEPLOYMENT   model deployment name, e.g. gpt-4o-mini
  AZURE_OPENAI_API_VERSION  optional, default below
  AZURE_OPENAI_API_KEY      optional; if unset, Entra ID (az login / managed identity / OIDC) is used
"""

from __future__ import annotations

import json
import os
import re

DEFAULT_API_VERSION = "2024-10-21"


class ModelResponseError(ValueError):
    """The model returned no usable JSON (refusal, empty or unparsable content)."""


def _client():
    endpoint = os.environ.get("AZURE_OPENAI_ENDPOINT")
    if not endpoint:
        raise SystemExit(
            "No model call: AZURE_OPENAI_ENDPOINT is not set. A live run needs an Azure OpenAI deployment "
            "(see ai/README.md); use --dry-run for the rules and the exact prompt."
        )
    try:
        from openai import AzureOpenAI
    except ImportError as exc:
        raise SystemExit("The openai package is missing: pip install -r ai/requirements.txt") from exc
    api_version = os.getenv("AZURE_OPENAI_API_VERSION", DEFAULT_API_VERSION)

    if os.getenv("AZURE_OPENAI_API_KEY"):
        return AzureOpenAI(azure_endpoint=endpoint, api_key=os.environ["AZURE_OPENAI_API_KEY"], api_version=api_version)

    from azure.identity import DefaultAzureCredential, get_bearer_token_provider

    token_provider = get_bearer_token_provider(DefaultAzureCredential(), "https://cognitiveservices.azure.com/.default")
    return AzureOpenAI(azure_endpoint=endpoint, azure_ad_token_provider=token_provider, api_version=api_version)


def _deployment() -> str:
    return os.getenv("AZURE_OPENAI_DEPLOYMENT", "gpt-4o-mini")


def parse_json_content(content: str | None) -> dict:
    """Parse the model's message content; anything but a JSON object is an error."""
    if not content:
        raise ModelResponseError("empty model response")
    try:
        data = json.loads(content)
    except json.JSONDecodeError as exc:
        raise ModelResponseError(f"model response is not valid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise ModelResponseError("model response is not a JSON object")
    return data


def chat_json(system: str, user: str, schema_name: str, schema: dict) -> tuple[dict, dict]:
    """Ask for a response constrained to a JSON schema (structured outputs).

    Returns (parsed JSON, metadata). The caller still validates the content: the schema
    constrains the shape, not whether the findings are true.
    """
    resp = _client().chat.completions.create(
        model=_deployment(),
        temperature=0,
        messages=[{"role": "system", "content": system}, {"role": "user", "content": user}],
        response_format={
            "type": "json_schema",
            "json_schema": {"name": schema_name, "schema": schema, "strict": True},
        },
    )
    msg = resp.choices[0].message
    meta = {
        "deployment": _deployment(),
        "model": getattr(resp, "model", None),
        "response_id": getattr(resp, "id", None),
        "api_version": os.getenv("AZURE_OPENAI_API_VERSION", DEFAULT_API_VERSION),
        "usage": resp.usage.model_dump() if getattr(resp, "usage", None) else None,
        "raw_content": msg.content,
    }
    try:
        if getattr(msg, "refusal", None):
            raise ModelResponseError(f"model refused: {msg.refusal}")
        return parse_json_content(msg.content), meta
    except ModelResponseError as exc:
        exc.meta = meta  # keep the raw response for the evidence file
        raise


def chat_text(system: str, user: str) -> str:
    resp = _client().chat.completions.create(
        model=_deployment(),
        messages=[{"role": "system", "content": system}, {"role": "user", "content": user}],
    )
    return resp.choices[0].message.content


_PATTERNS = [
    (re.compile(r"([a-zA-Z][a-zA-Z0-9+.-]*://)[^/\s:@]+:[^@\s/]+@"), r"\1<redacted>@"),
    (re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+"), "<email>"),
    (re.compile(r"\b[A-Z]{2}\d{2}[A-Z0-9]{4}\d{7}([A-Z0-9]?){0,16}\b"), "<iban>"),
    (re.compile(r"\b(?:\d[ -]?){13,19}\b"), "<card-or-account-no>"),
    (re.compile(r"(?i)(password|pwd|secret|token|key|sig)=([^\s&;\"]+)"), r"\1=<redacted>"),
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"), "<private-key>"),
]


def redact(text: str) -> str:
    """Strip obvious PII/secrets before anything is sent to a model."""
    for pattern, repl in _PATTERNS:
        text = pattern.sub(repl, text)
    return text

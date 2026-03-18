from __future__ import annotations

import base64
import json
import os
import queue
import sys
import tempfile
import threading
import time
import traceback
from dataclasses import dataclass
from typing import Any


def emit(payload: dict[str, Any]) -> None:
    print(json.dumps(payload, ensure_ascii=False), flush=True)


def load_dependencies() -> tuple[Any, Any, Any, Any]:
    try:
        import argostranslate.package as argos_package
        import argostranslate.translate as argos_translate
        import numpy as np
        from faster_whisper import WhisperModel
    except Exception as exc:  # pragma: no cover - startup failures are reported to UI
        emit(
            {
                "type": "error",
                "message": (
                    "Python依存関係を読み込めませんでした。"
                    " `./scripts/setup_backend.sh` を先に実行してください。"
                    f" detail={exc}"
                ),
            }
        )
        raise
    return argos_package, argos_translate, np, WhisperModel


ARGOS_PACKAGE, ARGOS_TRANSLATE, NP, WHISPER_MODEL = load_dependencies()


@dataclass
class AppConfig:
    model_name: str = "distil-large-v3"
    source_language: str = "en"
    translation_enabled: bool = True


class TranslatorBridge:
    def __init__(self) -> None:
        self._translator = None
        self._translator_pair: tuple[str, str] | None = None

    def translation_installed(self, source_language: str, target_language: str) -> bool:
        return self._resolve_translator(source_language, target_language) is not None

    def install(self, source_language: str, target_language: str) -> None:
        emit(
            {
                "type": "status",
                "message": f"Argos Translateの {source_language}->{target_language} モデルを取得中",
            }
        )
        ARGOS_PACKAGE.update_package_index()
        package = next(
            (
                candidate
                for candidate in ARGOS_PACKAGE.get_available_packages()
                if candidate.from_code == source_language and candidate.to_code == target_language
            ),
            None,
        )

        if package is None:
            raise RuntimeError(f"Argos Translate package {source_language}->{target_language} が見つかりません。")

        download_path = package.download()
        try:
            ARGOS_PACKAGE.install_from_path(download_path)
        finally:
            try:
                os.remove(download_path)
            except OSError:
                pass
        self._translator = None

    def translate(self, text: str, source_language: str, target_language: str) -> str:
        if not text:
            return ""
        translator = self._resolve_translator(source_language, target_language)
        if translator is None:
            return ""
        return translator.translate(text)

    def _resolve_translator(self, source_language: str, target_language: str):
        if self._translator is not None and self._translator_pair == (source_language, target_language):
            return self._translator

        installed_languages = ARGOS_TRANSLATE.get_installed_languages()
        source = next((lang for lang in installed_languages if lang.code == source_language), None)
        target = next((lang for lang in installed_languages if lang.code == target_language), None)
        if source is None or target is None:
            return None

        self._translator = source.get_translation(target)
        self._translator_pair = (source_language, target_language)
        return self._translator


class WhisperBridge:
    def __init__(self) -> None:
        self._model = None
        self._model_name = None

    def warmup(self, model_name: str) -> None:
        self._ensure_model(model_name)

    def transcribe(self, audio: Any, model_name: str, source_language: str) -> tuple[str, str]:
        model = self._ensure_model(model_name)
        language = None if source_language == "auto" else source_language
        segments, info = model.transcribe(
            audio,
            language=language,
            beam_size=1,
            best_of=1,
            temperature=0.0,
            condition_on_previous_text=False,
            vad_filter=False,
        )
        text = " ".join(segment.text.strip() for segment in segments).strip()
        detected_language = info.language or source_language
        return text, detected_language

    def _ensure_model(self, model_name: str):
        if self._model is not None and self._model_name == model_name:
            return self._model

        emit({"type": "status", "message": f"Whisper model {model_name} を読み込み中"})
        self._model = WHISPER_MODEL(model_name, device="cpu", compute_type="int8")
        self._model_name = model_name
        emit({"type": "status", "message": f"Whisper model {model_name} の準備が完了"})
        return self._model


class Backend:
    def __init__(self) -> None:
        self.config = AppConfig()
        self.translator = TranslatorBridge()
        self.whisper = WhisperBridge()
        self.command_queue: queue.Queue[dict[str, Any]] = queue.Queue()
        self.worker = threading.Thread(target=self._worker_loop, daemon=True)

    def run(self) -> None:
        self.worker.start()
        emit(
            {
                "type": "backend_ready",
                "translation_installed": self.translator.translation_installed("en", "ja"),
            }
        )

        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            try:
                payload = json.loads(line)
            except json.JSONDecodeError:
                emit({"type": "error", "message": "JSONの読み取りに失敗しました。"})
                continue

            self.command_queue.put(payload)
            if payload.get("type") == "shutdown":
                break

        self.command_queue.put({"type": "shutdown"})
        self.worker.join(timeout=2)

    def _worker_loop(self) -> None:
        while True:
            payload = self.command_queue.get()
            command_type = payload.get("type")
            try:
                if command_type == "shutdown":
                    return
                if command_type == "warmup":
                    self._handle_warmup(payload)
                elif command_type == "install_translation_model":
                    self._handle_install_translation_model(payload)
                elif command_type == "transcribe_preview":
                    self._handle_transcribe_preview(payload)
                elif command_type == "transcribe":
                    self._handle_transcribe(payload)
                else:
                    emit({"type": "error", "message": f"未対応のコマンドです: {command_type}"})
            except Exception as exc:  # pragma: no cover - surfaced in UI
                emit(
                    {
                        "type": "error",
                        "message": f"{command_type or 'unknown'} に失敗しました: {exc}",
                    }
                )
                traceback.print_exc(file=sys.stderr)

    def _handle_warmup(self, payload: dict[str, Any]) -> None:
        self.config.model_name = payload.get("model", self.config.model_name)
        self.config.source_language = payload.get("source_language", self.config.source_language)
        self.config.translation_enabled = bool(payload.get("translation_enabled", True))
        self.whisper.warmup(self.config.model_name)
        emit({"type": "status", "message": "Whisperウォームアップ完了"})

    def _handle_install_translation_model(self, payload: dict[str, Any]) -> None:
        source_language = payload.get("from_language", "en")
        target_language = payload.get("to_language", "ja")
        self.translator.install(source_language, target_language)
        emit({"type": "translation_ready", "message": "英日翻訳モデルのインストールが完了しました。"})

    def _handle_transcribe_preview(self, payload: dict[str, Any]) -> None:
        start_time = time.perf_counter()
        request_id = payload.get("request_id")
        model_name = payload.get("model", self.config.model_name)
        source_language = payload.get("source_language", self.config.source_language)
        sample_rate = int(payload.get("sample_rate", 16_000))
        audio_base64 = payload.get("audio_base64", "")

        audio = self._decode_audio(audio_base64, sample_rate)
        text, _ = self.whisper.transcribe(audio, model_name, source_language)

        emit(
            {
                "type": "preview",
                "request_id": request_id,
                "text": text,
                "latency_ms": (time.perf_counter() - start_time) * 1000,
            }
        )

    def _handle_transcribe(self, payload: dict[str, Any]) -> None:
        start_time = time.perf_counter()
        segment_id = payload.get("segment_id")
        trigger = payload.get("trigger", "silence")
        model_name = payload.get("model", self.config.model_name)
        source_language = payload.get("source_language", self.config.source_language)
        translation_enabled = bool(payload.get("translation_enabled", self.config.translation_enabled))
        sample_rate = int(payload.get("sample_rate", 16_000))
        audio_base64 = payload.get("audio_base64", "")

        audio = self._decode_audio(audio_base64, sample_rate)
        text, detected_language = self.whisper.transcribe(audio, model_name, source_language)
        translation = ""
        if translation_enabled:
            translation = self.translator.translate(text, detected_language, "ja")

        emit(
            {
                "type": "segment",
                "segment_id": segment_id,
                "trigger": trigger,
                "text": text,
                "translation": translation,
                "latency_ms": (time.perf_counter() - start_time) * 1000,
            }
        )

    @staticmethod
    def _decode_audio(audio_base64: str, sample_rate: int):
        pcm_bytes = base64.b64decode(audio_base64)
        pcm = NP.frombuffer(pcm_bytes, dtype=NP.int16).astype(NP.float32)
        audio = pcm / 32768.0
        if sample_rate != 16_000:
            raise RuntimeError("現在は 16kHz 音声のみサポートしています。")
        return audio


def main() -> int:
    try:
        backend = Backend()
        backend.run()
    except KeyboardInterrupt:
        return 0
    except Exception as exc:
        emit({"type": "error", "message": f"バックエンドが起動できませんでした: {exc}"})
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

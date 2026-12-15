# Аудит OneView от 28 августа 2026 года

Каталог `evidence/` хранит неизменяемый снимок и манифест с SHA-256.
Новые наблюдения со ссылкой на хэш записываются отдельно.
Карта проверок и инструкции в `owners/` обновляются вместе с кодом.

## Исходные материалы

- [Исходный аудит](evidence/OneView-Principal-Audit-2026-08-28.sha256-380578966f1004299739f15fdda0c070acd366225008e962da00a8d29e27c3d2.md)
- [Манифест доказательства](evidence/EVIDENCE-MANIFEST.json)
- [Контрольная сумма](evidence/SHA256SUMS)

Проверить целостность можно из корня проекта.

```sh
cd docs/audits/2026-08-28-principal/evidence
shasum -a 256 -c SHA256SUMS
```

Ожидаемый результат — `OK`.

## Карта исполнения

- [Общая карта](EXECUTION-MAP.md)
- [Окно, ввод и навигация](owners/GREEN-BASELINE.md)
- [Действия с файлом](owners/FILE-TRUTH.md)
- [Выпуск](owners/RELEASE.md)
- [Безопасность](owners/SECURITY.md)
- [Условные эксперименты](owners/CONDITIONAL-EXPERIMENTS.md)

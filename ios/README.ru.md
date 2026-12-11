# NEXIO SOCIAL AI для iPhone

Нативный порт Android-приложения (папка выше) на Swift и SwiftUI. Это не обёртка: правила, промпты,
конечные автоматы и схема базы данных перенесены один к одному, поэтому оба приложения ведут себя
одинаково и используют общие форматы данных (таблицы базы, структуру файла резервной копии, код сопряжения).

| | |
| --- | --- |
| Язык / интерфейс | Swift 6, SwiftUI |
| iOS | 17+ |
| Хранилище | SQLite через [GRDB](https://github.com/groue/GRDB.swift), те же таблицы и столбцы, что в схеме Android Room (v2) |
| Секреты | Keychain iOS (`ThisDeviceOnly`) |
| Сеть | `URLSession`; Anthropic, OpenAI, Groq, совместимые с OpenAI; Instagram Graph API; S3 (SigV4) |

## Структура

```
ios/
  Package.swift
  Sources/
    NexioDomain/  чистый Swift: модели, агенты, AI-шлюз, рабочий процесс контента, публикация в Instagram,
                  шифрование резервных копий, видеоконвейер   (порт модуля :domain)
    NexioData/    адаптеры провайдеров, Instagram Graph API, S3-хранилище, Keychain  (порт :data)
    NexioStore/   база GRDB, репозитории, хранение медиа                              (порт :data/db)
    NexioUI/      экраны SwiftUI и AppContainer (для компиляции нужен Xcode)         (порт :app)
  App/            тонкая точка входа приложения (@main)
  tools/          генераторы (см. ниже)
```

## Сборка

1. Установите **Xcode** из App Store (более 15 ГБ). Одних Command Line Tools недостаточно для сборки
   iOS-приложений, а макросы SwiftUI (`@State`) поставляются только с Xcode.
2. Основные модули собираются и запускаются на любом Mac даже без Xcode: `cd ios && swift build`.
3. Создайте целевой объект приложения (один раз):
   - Xcode > File > New > Project > **iOS > App**. Название `NexioSocialAI`, интерфейс SwiftUI, сохраните **внутри `ios/`**
     (получится `ios/NexioSocialAI.xcodeproj`).
   - Удалите созданные `ContentView.swift` и `...App.swift`, добавьте в таргет `App/NexioSocialAIApp.swift`.
   - Настройки таргета > **Frameworks, Libraries**: `+` > *Add Package Dependency* > *Add Local...* > выберите `ios/`,
     затем добавьте продукт **NexioUI**.
   - Укажите Bundle Identifier (например, `com.nexiolab.socialai`), вашу Team и Deployment Target iOS 17.
   - Иконка приложения: `design/play-store-icon-512.png` (Xcode требует 1024 x 1024; увеличьте или создайте заново через `tools/generate_icons.py`).
4. Запустите на симуляторе или подключённом iPhone.
5. Тесты: `swift test` (для XCTest нужен Xcode).

## Генерируемые файлы (вручную не править)

| Файл | Источник | Команда |
| --- | --- | --- |
| `Sources/NexioDomain/Generated/Msg.swift` | `domain/.../i18n/Msg.kt` | `python3 tools/gen_msg.py ../domain/src/main/kotlin/com/nexiolab/socialai/domain/i18n/Msg.kt > Sources/NexioDomain/Generated/Msg.swift` |
| `Sources/NexioUI/Resources/*.lproj/Localizable.strings` | Android `res/values*/strings*.xml` | `python3 tools/gen_strings.py ../app/src/main/res Sources/NexioUI/Resources` |
| `Sources/NexioStore/Schema.swift` | `data/schemas/*/2.json` | `python3 tools/gen_schema.py ../data/schemas/*/2.json > Sources/NexioStore/Schema.swift` |

Формулировки, где упоминается Android («Android Keystore», «Android остановил работу...»), генераторы заменяют на iOS-аналоги.

## Состояние порта

См. [PORTING.md](PORTING.md).

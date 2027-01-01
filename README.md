# NutriCut

Aplicativo mobile **Local-First** em **Flutter (Dart)** para rastreamento nutricional de alta eficiência voltado a dietas *cutting*, com entrada multimodal via **Google Gemini** (Áudio, Visão de Prato e OCR de Rótulos), leitor de código de barras (**Open Food Facts**), **Tabela TACO** embarcada em SQLite e sincronização descentralizada estilo Obsidian via **GitHub REST API v3**.

## Arquitetura (Clean Architecture + Riverpod 3)

```text
lib/
├── main.dart                                 # Bootstrap (SQLite FFI desktop, pt-BR, Riverpod)
├── app.dart                                  # MaterialApp (Dark/Light M3, pt_BR)
├── core/
│   ├── constants/app_constants.dart          # Metas padrão (2180 kcal, 30/45/25%), URLs, paths
│   ├── errors/app_exception.dart             # Exceções tipadas (IA, rede, GitHub, permissões)
│   ├── theme/app_theme.dart                  # Tema Dark (#121417/#1C1F24/#10B981/#F59E0B) e Light + tabular figures
│   └── utils/                                # DateUtils, TextNormalizer (sem acento), Haptics, PermissionService
├── domain/
│   ├── entities/                             # FoodItem, MealLogEntry, MealType, SavedMeal, UserSettings, DraftMealItem, SyncStatusState
│   └── repositories/                         # Interfaces puras (Food, MealLog, SavedMeal, Settings)
├── data/
│   ├── local/
│   │   ├── app_database.dart                 # SQLite (mobile + FFI desktop), índices, carga inicial TACO (165 alimentos), fila de sync
│   │   └── secure_storage_service.dart       # Android Keystore (RSA-OAEP + AES-GCM) / iOS Keychain para GEMINI_API_KEY e GITHUB_PAT
│   ├── remote/
│   │   ├── gemini_service.dart               # REST API direta + Structured Outputs JSON Schema (Áudio, Prato, Rótulo OCR, Texto, Test Connection)
│   │   ├── open_food_facts_service.dart      # Consulta EAN/UPC v2 com fallback kJ->kcal
│   │   └── github_sync_service.dart          # Sync particionado (/logs/YYYY-MM.json, /data/custom_foods.json, /data/settings.json) com merge UUID/updated_at e retry 409
│   └── repositories/                         # Implementações SQLite com marcação automática de partições pendentes
└── presentation/
    ├── providers/app_providers.dart          # Notifiers Riverpod 3 + SyncController com detecção de conectividade
    ├── screens/
    │   ├── home/home_screen.dart             # Dashboard executivo + fluxos multimodais
    │   ├── search/manual_search_screen.dart  # Busca SQLite com debounce + Estimativa IA + Pratos Favoritos (1 toque)
    │   ├── scanner/barcode_scanner_screen.dart # Scanner mobile_scanner + lanterna + digitação manual (desktop/etiquetas danificadas)
    │   ├── settings/settings_screen.dart     # Metas (sliders + gramas), Gemini + Teste, GitHub + Teste e Sync
    │   └── onboarding/setup_banner.dart      # Banner orientativo não-bloqueante para setup inicial
    └── widgets/                              # CalorieRingCard, MealSectionCard, MultimodalBottomBar, AudioRecordingSheet, ReviewItemsSheet, NutritionLabelEditorSheet, AiProcessingDialog, SyncStatusBadge
```

## Configuração Inicial no Aplicativo

1. **Google Gemini (Opcional para entrada por Voz, Foto e OCR):**
   - Crie uma chave no Google AI Studio e cole em **Configurações → Inteligência Artificial (Google Gemini)**.
   - Modelo padrão: `gemini-3.5-flash-lite` (editável).
   - Clique em **Testar Conexão** para validar.
2. **Sincronização Descentralizada via GitHub (Estilo Obsidian):**
   - Crie um repositório **privado** no GitHub (ex: `nutricut-data`) inicializado com a branch `main`.
   - Gere um *Fine-grained Personal Access Token* com permissão **Contents: Read and Write** apenas nesse repositório.
   - Preencha `Owner`, `Repositório`, `Branch` e `PAT` em **Configurações → Sincronização Descentralizada (GitHub)** e clique em **Testar e Sincronizar Agora**. As pastas `/logs` e `/data` são criadas automaticamente.
   - A chave da API Gemini e o PAT do GitHub ficam armazenados exclusivamente no `FlutterSecureStorage` (Android Keystore AES-GCM/RSA) e **nunca** são enviados ao repositório GitHub.

## Comandos de Desenvolvimento e Build

```bash
# 1. Instalar dependências
flutter pub get

# 2. Análise estática e testes automatizados
flutter analyze
flutter test

# 3. Compilar APK de Desenvolvimento AOT (instala lado a lado como "NutriCut DEV" / com.nutricut.nutricut.dev)
flutter build apk --release --flavor dev

# 4. Compilar APK de Produção (instala como "NutriCut" / com.nutricut.nutricut)
flutter build apk --release --flavor prod

# 5. (Recomendado) Compilar APKs menores por arquitetura (arm64-v8a / armeabi-v7a)
flutter build apk --release --flavor prod --split-per-abi

# 6. Build para Windows Desktop (suportado nativamente via sqflite_common_ffi)
flutter build windows --release
```

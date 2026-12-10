#!/bin/zsh
# ./build.sh        — собрать build/Rasklad.app, установить в /Applications и запустить
# ./build.sh test   — самопроверка
# ./build.sh dist   — собрать установщик build/Rasklad.dmg для другого Mac (без установки здесь)
set -e
cd "${0:A:h}"
mkdir -p build

if [[ "$1" == test ]]; then
  swiftc -swift-version 5 Sources/Layouts.swift Sources/Detector.swift Sources/Settings.swift Sources/Hint.swift Sources/Dictionary.swift Sources/Updater.swift Tests/main.swift -o build/selftest
  exec build/selftest
fi

APP=build/Rasklad.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp Info.plist $APP/Contents/
cp Rasklad.icns $APP/Contents/Resources/ # иконка: swift Tools/icon.swift build/Rasklad.iconset && iconutil -c icns …
# Словарь «IT-термины» внутри приложения — его ставит шаг окна настройки
DICT=ItDict/out/objects/ITTerms.dictionary
[[ -d $DICT ]] || python3 -I ItDict/build.py
ditto $DICT $APP/Contents/Resources/ITTerms.dictionary
# Универсальный бинарник: Apple Silicon и Intel, macOS 13+ (SMAppService).
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos13 Sources/*.swift -o build/Rasklad-$arch
done
lipo -create build/Rasklad-arm64 build/Rasklad-x86_64 -output $APP/Contents/MacOS/Rasklad
rm build/Rasklad-arm64 build/Rasklad-x86_64

# Подпись: Developer ID (права TCC привязаны к Team ID, Gatekeeper после нотаризации пускает без вопросов),
# иначе самодельный «Rasklad Dev» (права переживают пересборку), иначе ad-hoc (права слетают).
# RASKLAD_SIGN="Rasklad Dev" ./build.sh dist — собрать со старой подписью (переходный выпуск).
SIGN=${RASKLAD_SIGN:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}
if [[ -z $SIGN ]] && security find-identity -p codesigning | grep -q '"Rasklad Dev"'; then SIGN="Rasklad Dev"; fi
if [[ $SIGN == "Developer ID"* ]]; then
  codesign --force --options runtime --timestamp -s "$SIGN" $APP
elif [[ -n $SIGN ]]; then
  codesign --force -s "$SIGN" $APP
else
  codesign --force -s - $APP
  echo "внимание: нет сертификата, подпись ad-hoc — права слетят"
fi
echo "подпись: ${SIGN:-ad-hoc}"
echo "готово: $APP"

if [[ "$1" == dist ]]; then
  STAGE=build/dmg
  rm -rf $STAGE build/Rasklad.dmg build/Rasklad.zip
  mkdir -p $STAGE
  ditto $APP $STAGE/Rasklad.app
  ln -s /Applications $STAGE/Applications
  cp INSTALL.txt "$STAGE/Установка.txt"
  cp INSTALL.en.txt "$STAGE/Install.txt"
  hdiutil create -volname Rasklad -srcfolder $STAGE -format UDZO -quiet build/Rasklad.dmg
  rm -rf $STAGE
  # Нотаризация: профиль в связке ключей создаётся один раз командой
  # xcrun notarytool store-credentials rasklad-notary --apple-id <почта> --team-id <Team ID>
  if [[ $SIGN == "Developer ID"* ]]; then
    codesign --force --timestamp -s "$SIGN" build/Rasklad.dmg
    xcrun notarytool submit build/Rasklad.dmg --keychain-profile rasklad-notary --wait
    xcrun stapler staple build/Rasklad.dmg
    spctl -a -t open --context context:primary-signature -v build/Rasklad.dmg
  fi
  echo "установщик: build/Rasklad.dmg"
  exit 0
fi

# Одно место установки — то же, что при установке из DMG (права привязаны к подписи, не к пути).
pkill -x Rasklad || true
# ждём, пока старая копия завершится: иначе open лишь активирует её, и после выхода ничего не запустится
for _ in {1..50}; do pgrep -x Rasklad >/dev/null || break; sleep 0.1; done
rm -rf /Applications/Rasklad.app && ditto $APP /Applications/Rasklad.app
echo "установлено: /Applications/Rasklad.app"
open /Applications/Rasklad.app

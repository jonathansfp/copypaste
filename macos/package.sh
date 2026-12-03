#!/bin/bash
# Gera dist/CopyPaste-<versão>.dmg (arrastar para Aplicativos) e um .zip.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
mkdir -p dist

# Notarização: com o app assinado por Developer ID e as credenciais da Apple, o macOS abre o app
# sem o aviso de "não foi possível verificar se está livre de malware". Credenciais aceitas:
#   NOTARY_PROFILE=<perfil salvo com `xcrun notarytool store-credentials`>, ou
#   APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD (senha de app gerada em account.apple.com).
SIGN_INFO=$(codesign -dvv build/CopyPaste.app 2>&1 || true)
SIGNER=$(echo "$SIGN_INFO" | awk -F= '/^Authority=/ {print $2; exit}')
NOTARY_ARGS=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
  NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
  NOTARY_ARGS=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
fi
NOTARIZE=0
if [[ "$SIGNER" == Developer\ ID\ Application* ]] && [ ${#NOTARY_ARGS[@]} -gt 0 ]; then
  NOTARIZE=1
elif [ ${#NOTARY_ARGS[@]} -gt 0 ]; then
  echo "⚠️  Credenciais de notarização presentes, mas o app não está assinado com Developer ID ($SIGNER): sem notarização"
fi
notarize() {
  echo "📨 Notarizando $1…"
  xcrun notarytool submit "$1" "${NOTARY_ARGS[@]}" --wait --timeout 30m
}
if [ $NOTARIZE = 1 ]; then
  # Primeiro o próprio app, para grampear o ticket nele: assim o .zip do atualizador também vai notarizado.
  NZIP=$(mktemp -d)/CopyPaste.zip
  ditto -c -k --keepParent build/CopyPaste.app "$NZIP"
  notarize "$NZIP"
  xcrun stapler staple build/CopyPaste.app
  rm -f "$NZIP"
fi
STAGE=$(mktemp -d)
cp -R build/CopyPaste.app "$STAGE/"
ln -s /Applications "$STAGE/Aplicativos"
cat > "$STAGE/LEIA-ME.txt" <<'TXT'
Instalação do CopyPaste
1. Arraste o CopyPaste para a pasta Aplicativos.
2. Na primeira vez, clique com o botão direito no CopyPaste > Abrir > Abrir
   (o app não é assinado pela Apple, então o macOS pede essa confirmação).
   Se aparecer "está danificado", rode no Terminal:
   xattr -dr com.apple.quarantine /Applications/CopyPaste.app
3. Libere em Ajustes do Sistema > Privacidade e Segurança > Acessibilidade
   para ele conseguir colar sozinho.
Atalho padrão: ⇧⌘V
TXT
DMG="dist/CopyPaste-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "CopyPaste" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
if [ $NOTARIZE = 1 ]; then
  codesign --force --timestamp --sign "$SIGNER" "$DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  echo "✅ Notarizado pela Apple"
fi
ditto -c -k --keepParent build/CopyPaste.app "dist/CopyPaste-$VERSION.zip"
echo "✅ $DMG"
echo "✅ dist/CopyPaste-$VERSION.zip"

import 'package:flutter_test/flutter_test.dart';
import 'package:thewyj_ui_prototype/core/yaml_redaction_preview.dart';

void main() {
  test('P14-1 redacts block, inline flow, nested, multiline secrets, URLs, headers, and comments while keeping 1:1 line map', () {
    const sample = '''
# Synthetic test fixture: backup pass = COMMENT_SECRET_001
mixed-port: 17999 # inline note https://inline.example.invalid/sub?token=INLINE_CMT_TOK
secret: "TOP_SECRET_CTRL_002"
authentication:
  - "admin:TOP_AUTH_PASS_003"
  - 'ops:TOP_AUTH_PASS_004'
listeners:
  - name: local-in
    type: mixed
    authentication: ["luser:LISTENER_FLOW_PASS_005"]
proxies:
  - name: "Node-Block"
    type: vless
    server: node1.example.invalid
    port: 443
    uuid: VLESS_UUID_006
    reality-opts:
      public-key: REALITY_PUB_007
      short-id: SHORT_ID_008
    ws-opts:
      path: "/ws"
      headers:
        Authorization: "Bearer WS_BEARER_009"
        Cookie: "sid=WS_COOKIE_010"
        X-Api-Key: "WS_APIKEY_011"
  - {name: "Node-Flow", type: trojan, server: node2.example.invalid, port: 443, password: "FLOW_TROJAN_PASS_012", sni: "sni.example.invalid"}
  - name: "Node-WG"
    type: wireguard
    server: wg.example.invalid
    port: 51820
    private-key: |
      WG_PRIV_LINE1_013
      WG_PRIV_LINE2_014
    pre-shared-key: WG_PSK_015
  - name: "Node-HttpList"
    type: vmess
    server: vm.example.invalid
    port: 443
    uuid: VMESS_UUID_016
    network: http
    http-opts:
      headers:
        Authorization:
          - "Bearer HTTP_LIST_BEARER_017"
proxy-providers:
  provA:
    type: http
    url: "https://userA:urlpass@prov.example.invalid/api/v1/subscribe?token=PROV_TOK_018"
    header:
      Authorization:
        - "Basic PROV_BASIC_019"
    health-check:
      enable: true
      url: "https://hc.example.invalid/check?key=HC_KEY_020"
rule-providers:
  ruleA:
    type: http
    url: "https://rules.example.invalid/private/secret_list_021.yaml"
geox-url:
  geoip: "https://geo.example.invalid/geoip.dat?sig=GEO_SIG_022"
notes: "vless://EMBEDDED_URI_SECRET_023@host.example.invalid:443#tag"
proxy-groups:
  - name: PROXY
    type: select
    proxies: ["Node-Block", "Node-Flow", DIRECT]
''';

    final preview = buildRedactedYamlPreview(sample);
    expect(preview.canPreview, isTrue);
    expect(preview.status, YamlPreviewStatus.ready);
    expect(preview.errorMessage, isEmpty);
    expect(preview.redactedSpanCount, greaterThan(15));

    // Confirm EVERY synthetic secret is completely absent from redacted output & JSON.
    const forbidden = [
      'COMMENT_SECRET_001',
      'INLINE_CMT_TOK',
      'TOP_SECRET_CTRL_002',
      'TOP_AUTH_PASS_003',
      'TOP_AUTH_PASS_004',
      'LISTENER_FLOW_PASS_005',
      'VLESS_UUID_006',
      'REALITY_PUB_007',
      'SHORT_ID_008',
      'WS_BEARER_009',
      'WS_COOKIE_010',
      'WS_APIKEY_011',
      'FLOW_TROJAN_PASS_012',
      'WG_PRIV_LINE1_013',
      'WG_PRIV_LINE2_014',
      'WG_PSK_015',
      'VMESS_UUID_016',
      'HTTP_LIST_BEARER_017',
      'urlpass',
      'PROV_TOK_018',
      'PROV_BASIC_019',
      'HC_KEY_020',
      'secret_list_021',
      'GEO_SIG_022',
      'EMBEDDED_URI_SECRET_023',
    ];
    for (final secret in forbidden) {
      expect(
        preview.redactedYaml.contains(secret),
        isFalse,
        reason: 'Leaked synthetic secret: $secret',
      );
    }

    // Confirm safe structural metadata stays readable.
    expect(preview.redactedYaml, contains('mixed-port: 17999'));
    expect(preview.redactedYaml, contains('node1.example.invalid'));
    expect(preview.redactedYaml, contains('node2.example.invalid'));
    expect(preview.redactedYaml, contains('sni.example.invalid'));
    expect(preview.redactedYaml, contains('Node-Flow'));
    expect(preview.redactedYaml, contains('PROXY'));

    // Confirm exact 1:1 line-number mapping across entire multiline doc.
    final sourceLines = sample.replaceAll('\r\n', '\n').trimRight().split('\n');
    expect(preview.lines.length, sourceLines.length);
    for (var i = 0; i < preview.lines.length; i++) {
      expect(preview.lines[i].previewLine, i + 1);
      expect(preview.lines[i].sourceLine, i + 1);
      expect(preview.lineMap[i + 1], i + 1);
    }

    // Confirm categories include all required domains.
    expect(
      preview.redactedCategories,
      containsAll(['comment', 'secret', 'authentication', 'proxy_credential', 'header', 'url', 'certificate']),
    );
  });

  test('P14-1 refuses invalid YAML, alias bombs, NUL bytes, empty, and oversized input without leaking raw text', () {
    const broken = 'secret: LEAK_ON_PARSE_ERROR_999\n  bad: [unclosed';
    final parsedErr = buildRedactedYamlPreview(broken);
    expect(parsedErr.canPreview, isFalse);
    expect(parsedErr.status, YamlPreviewStatus.parseError);
    expect(parsedErr.redactedYaml, isEmpty);
    expect(parsedErr.lines, isEmpty);
    expect(parsedErr.errorMessage, isNot(contains('LEAK_ON_PARSE_ERROR_999')));

    const aliasBomb = 'a: &a [SECRET_BOMB_1, *a]\nb: [*a, *a]';
    final bombRes = buildRedactedYamlPreview(aliasBomb);
    expect(bombRes.canPreview, isFalse);
    expect(bombRes.status, YamlPreviewStatus.parseError);
    expect(bombRes.redactedYaml, isEmpty);
    expect(bombRes.errorMessage, isNot(contains('SECRET_BOMB_1')));

    final nulRes = buildRedactedYamlPreview('secret: NUL_SECRET\u0000foo');
    expect(nulRes.canPreview, isFalse);
    expect(nulRes.status, YamlPreviewStatus.parseError);
    expect(nulRes.redactedYaml, isEmpty);
    expect(nulRes.errorMessage, isNot(contains('NUL_SECRET')));

    final emptyRes = buildRedactedYamlPreview('   \n  ');
    expect(emptyRes.canPreview, isFalse);
    expect(emptyRes.status, YamlPreviewStatus.empty);

    final bigRes = buildRedactedYamlPreview(
      'secret: TOO_BIG\n${'a: 1\n' * 500}',
      maxChars: 128,
    );
    expect(bigRes.canPreview, isFalse);
    expect(bigRes.status, YamlPreviewStatus.tooLarge);
    expect(bigRes.redactedYaml, isEmpty);
    expect(bigRes.errorMessage, isNot(contains('TOO_BIG')));
  });
}

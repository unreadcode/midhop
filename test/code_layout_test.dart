import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/code_layout.dart';
import 'package:tapira/engine/format.dart';

String? lay(String text, Syntax syntax) => layOut(text, syntax)?.text;

/// All but the white space.
String bare(String s) => s.replaceAll(RegExp(r'\s+'), '');

void main() {
  test('scripts', () {
    const script =
        r'!function(e,t){"use strict";var n=1,r=[1,2],o={a:1,b(){return-1},"c":{}};if(e)return t;else if(!t){for(var i=0;i<n;i++)r[i]+=- -i}else n=e?t:/[/]\//g.test(`a${`}`}b`);switch(n){case 1:case 2:f();break;default:g()}do{h()}while(0);try{a()}catch{b()}finally{c()}return x=>({y:x,...o})}(window,1..z);class A extends B{static #p=1;get q(){return this.#p}[r](){}}function*s(){yield*t}/re/.test(u)';
    final laid = lay(script, Syntax.js)!;
    expect(laid, r'''
!function(e, t) {
  "use strict";
  var n = 1,
    r = [1, 2],
    o = {
      a: 1,
      b() {
        return -1
      },
      "c": {}
    };
  if (e) return t;
  else if (!t) {
    for (var i = 0; i < n; i++) r[i] += - -i
  } else n = e ? t : /[/]\//g.test(`a${`}`}b`);
  switch (n) {
    case 1:
    case 2:
      f();
      break;
    default:
      g()
  }
  do {
    h()
  } while (0);
  try {
    a()
  } catch {
    b()
  } finally {
    c()
  }
  return x => ({
    y: x,
    ...o
  })
}(window, 1..z);
class A extends B {
  static #p = 1;
  get q() {
    return this.#p
  }
  [r]() {}
}
function * s() {
  yield * t
}
/re/.test(u)''');
    expect(bare(laid), bare(script));
  });

  test('white space that means something in a script stays', () {
    expect(lay('a=b\nc=d;return\nx;1 .y;i++ +j;a- --b;p.catch(q)/2;"${'x' * 800}"', Syntax.js), '''
a = b
c = d;
return
x;
1 .y;
i++ + j;
a - --b;
p.catch(q) / 2;
"${'x' * 800}"''');
    expect(
      lay('a();// one\nb();/* two */c("${'x' * 300}")//# three', Syntax.js),
      'a();\n// one\nb();\n/* two */\nc("${'x' * 300}") //# three',
    );
  });

  test('code with lines keeps them', () {
    const script = 'function a () {\n    // why\n    return {b:1}\n}\n\na ()';
    final code = layOut('$script\n', Syntax.js)!;
    expect(code.text, script);
    expect(Lines(code.text, brackets: code.brackets).folds, {0: 3});
    const sheet = 'a,\nb {\n\tcolor:red;\n}';
    expect(lay(sheet, Syntax.css), 'a,\nb {\n color:red;\n}');
  });

  test('style sheets', () {
    const sheet =
        '@charset "x";/*! c */a:hover,b>c::before{color:#fff;background:url(data:a;b,c) no-repeat,red;margin:-1px 0}@media (max-width:9px) and (x){.d{--e:1;width:calc(1px + 2px)}.f{}}';
    final laid = lay(sheet, Syntax.css)!;
    expect(laid, '''
@charset "x";
/*! c */
a:hover,
b>c::before {
  color: #fff;
  background: url(data:a;b,c) no-repeat, red;
  margin: -1px 0
}

@media (max-width:9px) and (x) {
  .d {
    --e: 1;
    width: calc(1px + 2px)
  }
  .f {}
}''');
    expect(bare(laid), bare(sheet));
  });

  test('pages', () {
    const page =
        '<!DOCTYPE html><html><head><meta charset=utf-8><title>A b</title><style>a{b:c}</style><script>a();b()</script><script type="application/json">{"a":[1]}</script></head><body class="x  y" hidden><!-- no --><p>One <b>two</b>, <a href=/x?a=1>three</a>.<p>Four<br>five<ul><li>1<li><div>2</div></ul><pre>\n  a\n b</pre><img src="a>b"/></body></html>';
    final laid = lay(page, Syntax.html)!;
    expect(laid, '''
<!DOCTYPE html>
<html>
<head>
  <meta charset=utf-8>
  <title>A b</title>
  <style>
    a {
      b: c
    }
  </style>
  <script>
    a();
    b()
  </script>
  <script type="application/json">
    {
      "a": [
        1
      ]
    }
  </script>
</head>
<body class="x  y" hidden>
  <!-- no -->
  <p>One <b>two</b>, <a href=/x?a=1>three</a>.
  <p>Four<br>five
  <ul>
    <li>1
    <li>
      <div>2</div>
  </ul>
  <pre>
  a
 b</pre>
  <img src="a>b"/>
</body>
</html>''');
    expect(bare(laid), bare(page));
  });

  test('XML', () {
    const xml =
        '<?xml version="1.0"?><a:r xmlns:a="u"><Item id="1"><n>x &amp; y</n><e/></Item><![CDATA[<z>\n  q]]>t</a:r>';
    final code = layOut(xml, Syntax.xml)!;
    expect(code.text, '''
<?xml version="1.0"?>
<a:r xmlns:a="u">
  <Item id="1">
    <n>x &amp; y</n>
    <e/>
  </Item>
  <![CDATA[<z>
    q]]>
  t
</a:r>''');
    expect(Lines(code.text, brackets: code.brackets).folds, {1: 9, 2: 5});
  });

  test('colours cover the text', () {
    final code = layOut('var a="b";/* c\nd */if(a)f(1)', Syntax.js)!, lines = Lines(code.text);
    for (var i = 0; i < lines.length; i++) {
      expect(code.parts(lines.start(i), lines.start(i) + lines[i].length).map((p) => p.$2).join(), lines[i]);
    }
    expect(code.parts(0, 9), [(CodePart.word, 'var'), (null, ' a'), (CodePart.mark, '='), (CodePart.text, '"b"')]);
    expect(code.parts(code.text.indexOf('d */'), code.text.indexOf('d */') + 4), [(CodePart.mark, 'd */')]);
  });

  test('broken code does no harm', () {
    for (final s in [
      '}',
      '{',
      ')(',
      '"',
      '`\${',
      '/*',
      '<',
      '<a',
      '<a b="',
      '</a>',
      '<!--',
      '<script>',
      'a:',
      '/',
      '@',
      '\\',
      '{{{}',
      ';;;',
    ]) {
      for (final syntax in Syntax.values) {
        expect(bare(lay(s, syntax)!), bare(s), reason: '$syntax $s');
      }
    }
    expect(lay('<a>' * 1000, Syntax.xml), null);
    expect(bare(lay('{' * 20000, Syntax.js)!), '{' * 20000);
  });

  // Files to try by hand: LAYOUT_IN and LAYOUT_OUT name folders.
  test('files', () {
    for (final f in Directory(Platform.environment['LAYOUT_IN']!).listSync().whereType<File>()) {
      final text = f.readAsStringSync(), name = f.uri.pathSegments.last, clock = Stopwatch()..start();
      final code = layOut(text, Syntax.values.byName(name.split('.').last));
      if (code == null) continue;
      File('${Platform.environment['LAYOUT_OUT']}/$name').writeAsStringSync(code.text);
      printOnFailure(name);
      // ignore: avoid_print
      print('$name ${text.length} ${clock.elapsedMilliseconds} ms ${bare(code.text) == bare(text)}');
    }
  }, skip: Platform.environment['LAYOUT_IN'] == null);
}

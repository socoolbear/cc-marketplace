// 화면 값 재기 — 브라우저 페이지 안에서 실행한다. 읽기만 하고 누르지 않는다.
//
//   이 파일의 글을 그대로 한 번 실행한 뒤 (page.evaluate(글) 이나 개발자 도구 콘솔) 부른다. 셋 다 글 (TSV) 이나 좌표를 돌려준다.
//
//   screenMeasure.elements({ root, frame, start, at })   요소를 꼭 잴 항목마다 한 줄로 낸다 (대조 줄, 화면 값만)
//   screenMeasure.behavior({ root, frame, start, at })   넘침 · 겹침 · 낱말 꺾임 · 커서 · 초점 테두리 (동작 줄)
//   screenMeasure.centerOf(글자, 순서)                    그 글자가 있는 요소를 화면 가운데로 옮기고 가운데 좌표를 낸다 (마우스를 올릴 자리)
//
//   root   CSS 선택자 (shadow DOM 안까지 찾는다) 또는 `text=제목` (그 제목을 담은 가장 가까운 상자). 없으면 body.
//          떠 있는 것은 연 뒤에 `[role=tooltip]` · `[role=menu]` · `[role=dialog]` 로 잰다
//   frame  결과표의 「프레임 · 조건」 칸. 올린 모양은 마우스를 옮긴 뒤 다시 불러 잰다
//
// 들어갈 수 없는 자리 (닫힌 shadow DOM · 다른 문서의 iframe) 는 `# 못 읽음` 줄로 알린다.
(() => {
  const COLUMNS = ['번호', '부분', '프레임 · 조건', '요소', '종류', '항목', '기준 값', '화면 값', '판정', '근거', '읽은 때'];
  const ICON_MAX = 48;
  const LINE_MAX = 2;
  const SIDES = ['Top', 'Right', 'Bottom', 'Left'];
  const SIDE_NAMES = ['위', '오른쪽', '아래', '왼쪽'];
  const PRESSABLE = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[onclick],[role=button],[role=link],[role=tab],[role=menuitem],[role=menuitemcheckbox],[role=menuitemradio],[role=option],[role=checkbox],[role=radio],[role=switch],[role=combobox]';
  const SHAPES = 'path,circle,ellipse,rect,line,polyline,polygon,use,text';
  const SKIPPED = ['STYLE', 'SCRIPT', 'TEMPLATE', 'NOSCRIPT', 'HEAD', 'META', 'LINK'];
  const ALIGNMENTS = { 'flex-start': '시작', start: '시작', left: '시작', normal: '시작', stretch: '시작', center: '가운데', 'flex-end': '끝', end: '끝', right: '끝', 'space-between': '양 끝', 'space-around': '양 끝', 'space-evenly': '양 끝', baseline: '글자 기준선' };
  const TEXT_ALIGNMENTS = { start: '왼쪽', left: '왼쪽', '-webkit-left': '왼쪽', center: '가운데', '-webkit-center': '가운데', end: '오른쪽', right: '오른쪽', '-webkit-right': '오른쪽', justify: '양 끝' };
  const IMAGE_FITS = { cover: '채움', contain: '맞춤', fill: '늘림', none: '원래 크기', 'scale-down': '맞춤' };

  const round = (value) => Math.round((parseFloat(value) || 0) * 10) / 10;
  const oneLine = (text) => String(text ?? '').replace(/\s+/g, ' ').trim();
  const sizeOf = (rect) => `${round(rect.width)}×${round(rect.height)}`;

  // ---------- 색 ----------

  const canvas = document.createElement('canvas').getContext('2d', { willReadFrequently: true });

  // rgb() 가 아닌 표기 (color() · oklch()) 는 캔버스에 칠해 읽는다
  function channelsOf(color) {
    if (/^rgba?\(/.test(color)) {
      const [red, green, blue, alpha = 1] = color.match(/[\d.]+/g).map(Number);
      return [red, green, blue, alpha];
    }

    canvas.clearRect(0, 0, 1, 1);
    canvas.fillStyle = '#000';
    canvas.fillStyle = color;
    canvas.fillRect(0, 0, 1, 1);
    const [red, green, blue, alpha] = canvas.getImageData(0, 0, 1, 1).data;

    return [red, green, blue, alpha / 255];
  }

  // 안 보이는 색은 빈 글
  function hexOf(color, opacity = 1) {
    if (!color || color === 'none') {
      return '';
    }

    if (color.startsWith('url(')) {
      return '그라데이션';
    }

    const [red, green, blue, ownAlpha] = channelsOf(color);
    const alpha = ownAlpha * opacity;

    if (alpha === 0) {
      return '';
    }

    const hex = [red, green, blue].map((channel) => Math.round(channel).toString(16).padStart(2, '0')).join('');

    return `#${hex}${alpha < 1 ? `@${Number(alpha.toFixed(2))}` : ''}`;
  }

  // ---------- 화면 나무 (shadow DOM · slot 포함) ----------

  function childrenOf(element) {
    if (element.shadowRoot) {
      return [...element.shadowRoot.children];
    }

    if (element.tagName === 'SLOT') {
      const assigned = element.assignedElements({ flatten: true });
      return assigned.length ? assigned : [...element.children];
    }

    return [...element.children];
  }

  const parentOf = (element) => element.assignedSlot || element.parentElement || element.getRootNode().host || null;

  function walk(element, visit) {
    if (SKIPPED.includes(element.tagName)) {
      return;
    }

    const style = getComputedStyle(element);

    if (style.display === 'none' || style.opacity === '0') {
      return;
    }

    visit(element, style);

    if (element.tagName.toLowerCase() !== 'svg') {
      childrenOf(element).forEach((child) => walk(child, visit));
    }
  }

  function findAll(selector, scope = document) {
    const found = [...scope.querySelectorAll(selector)];
    const hosts = [...scope.querySelectorAll('*')].filter((element) => element.shadowRoot);

    return [...found, ...hosts.flatMap((host) => findAll(selector, host.shadowRoot))];
  }

  function ownTextNodes(element) {
    if (element.shadowRoot) {
      return [];
    }

    const assigned = element.tagName === 'SLOT' ? element.assignedNodes({ flatten: true }) : [];

    return (assigned.length ? assigned : [...element.childNodes]).filter((node) => node.nodeType === Node.TEXT_NODE && node.textContent.trim());
  }

  function textOf(element) {
    if (['INPUT', 'TEXTAREA'].includes(element.tagName) && !['checkbox', 'radio'].includes(element.type)) {
      return oneLine(element.value || element.placeholder);
    }

    return ownTextNodes(element).map((node) => oneLine(node.textContent)).join(' / ');
  }

  function deepText(element) {
    const parts = [];
    walk(element, (inner) => parts.push(textOf(inner)));

    return oneLine(parts.filter(Boolean).join(' '));
  }

  function textRect(element) {
    const nodes = ownTextNodes(element);

    if (!nodes.length) {
      return element.getBoundingClientRect();
    }

    const range = document.createRange();
    range.setStartBefore(nodes[0]);
    range.setEndAfter(nodes[nodes.length - 1]);

    return range.getBoundingClientRect();
  }

  const isShown = (element, style, rect) => style.visibility === 'visible' && rect.width > 0 && rect.height > 0 && !(rect.width <= 1 && rect.height <= 1);

  function hasFrame(style) {
    return style.borderTopLeftRadius !== '0px' || style.boxShadow !== 'none' || SIDES.some((side) => borderWidth(style, side) > 0);
  }

  function findRoot(root) {
    if (!root) {
      return document.body;
    }

    const title = root.startsWith('text=') ? root.slice(5) : null;
    const candidates = title === null ? findAll(root) : findAll('*').filter((element) => textOf(element) === title);
    const shown = candidates.filter((element) => element.getBoundingClientRect().width > 0);

    if (shown.length !== 1) {
      throw new Error(`root 「${root}」 에 맞는 보이는 요소가 ${shown.length}개다 — 하나만 맞게 좁힌다`);
    }

    if (title === null) {
      return shown[0];
    }

    let box = parentOf(shown[0]);

    while (box && !hasFrame(getComputedStyle(box))) {
      box = parentOf(box);
    }

    if (!box) {
      throw new Error(`제목 「${title}」 을 담은 상자를 찾지 못했다 — CSS 선택자로 준다`);
    }

    return box;
  }

  // 근거에 적는 자리. shadow DOM 을 건너는 곳은 >>> 로 적는다
  function pathOf(element, root) {
    const steps = [];
    let current = element;

    while (current && current !== root) {
      const parent = current.parentElement;
      const siblings = [...(parent || current.getRootNode()).children].filter((sibling) => sibling.tagName === current.tagName);
      const position = siblings.length > 1 ? `:nth-of-type(${siblings.indexOf(current) + 1})` : '';
      const crossesShadow = !parent && current.getRootNode().host;

      steps.unshift(`${crossesShadow ? '>>> ' : ''}${current.tagName.toLowerCase()}${position}`);
      current = parent || current.getRootNode().host;
    }

    return steps.join(' > ').replace(/> >>>/g, '>>>') || element.tagName.toLowerCase();
  }

  // ---------- 항목 값 ----------

  const borderWidth = (style, side) => (style[`border${side}Style`] === 'none' || !hexOf(style[`border${side}Color`]) ? 0 : parseFloat(style[`border${side}Width`]));

  function radiusOf(style, rect) {
    const half = Math.min(rect.width, rect.height) / 2;
    const corners = ['TopLeft', 'TopRight', 'BottomRight', 'BottomLeft'].map((corner) => {
      const value = style[`border${corner}Radius`];
      return value.includes('%') ? (parseFloat(value) / 100) * Math.min(rect.width, rect.height) : parseFloat(value);
    });

    if (half > 0 && corners.every((corner) => corner >= half)) {
      return '둥글게';
    }

    return new Set(corners).size === 1 ? String(round(corners[0])) : corners.map(round).join('/');
  }

  // 「색 x y 흐림 번짐 [inset]」 을 「x y 흐림 번짐 색」 으로 바꾼다
  function shadowOf(style) {
    if (style.boxShadow === 'none') {
      return '없음';
    }

    const shadows = style.boxShadow.split(/,(?![^(]*\))/).map((shadow) => {
      const color = shadow.match(/[a-z-]+\([^)]*\)|#[0-9a-f]+/i)?.[0] || '';
      const lengths = shadow.replace(color, '').match(/-?[\d.]+px/g).map(round);

      return hexOf(color) && `${/inset/.test(shadow) ? '안쪽 ' : ''}${lengths.join(' ')} ${hexOf(color)}`;
    });

    return shadows.filter(Boolean).sort().join(' | ') || '없음';
  }

  function backgroundOf(style) {
    const color = hexOf(style.backgroundColor);
    const gradient = /gradient/.test(style.backgroundImage) ? '그라데이션' : '';

    return [color, gradient].filter(Boolean).join(' + ') || '없음';
  }

  function directionOf(style) {
    const isRow = /flex/.test(style.display) ? !style.flexDirection.startsWith('column') : /grid|table-row/.test(style.display);

    return isRow ? '가로' : '세로';
  }

  // 자기 상자가 없는 자식 (slot · display: contents) 은 그 안의 것으로 바꾼다
  function laidOutChildren(element) {
    return childrenOf(element).flatMap((child) => (getComputedStyle(child).display === 'contents' ? laidOutChildren(child) : [child]));
  }

  // 속성이 아니라 실제로 벌어진 거리를 잰다 (margin 으로 벌린 것도 잡힌다)
  function gapOf(element, style) {
    const isHorizontal = directionOf(style) === '가로';
    const rects = laidOutChildren(element)
      .filter((child) => !/absolute|fixed/.test(getComputedStyle(child).position))
      .map((child) => child.getBoundingClientRect())
      .filter((rect) => rect.width > 0 && rect.height > 0);

    if (rects.length < 2) {
      return '없음';
    }

    if (style.justifyContent.startsWith('space-')) {
      return '양 끝 맞춤';
    }

    const gaps = rects.slice(1)
      .map((rect, index) => (isHorizontal ? rect.left - rects[index].right : rect.top - rects[index].bottom))
      .filter((gap) => gap > -1)
      .map(round);

    return [...new Set(gaps)].length === 1 ? String(gaps[0]) : gaps.join('/');
  }

  function alignmentOf(style) {
    const main = /flex|grid/.test(style.display) ? ALIGNMENTS[style.justifyContent] : '시작';
    const cross = /flex|grid/.test(style.display) ? ALIGNMENTS[style.alignItems] : '시작';

    return `${directionOf(style)} ${main || style.justifyContent}/${cross || style.alignItems}`;
  }

  function boxValues(element, style, rect) {
    return {
      크기: sizeOf(rect),
      '안쪽 여백': SIDES.map((side) => round(style[`padding${side}`])).join('/'),
      '사이 간격': gapOf(element, style),
      모서리: radiusOf(style, rect),
      그림자: shadowOf(style),
      배경: backgroundOf(style),
      정렬: alignmentOf(style),
    };
  }

  function borderValues(style, rect) {
    const widths = SIDES.map((side) => borderWidth(style, side));
    const used = SIDES.filter((_, index) => widths[index] > 0);
    const thickness = new Set(widths.filter((width) => width > 0));

    return {
      '있고 없음': '있음',
      '어느 변': used.length === 4 ? '네 변' : used.map((side) => SIDE_NAMES[SIDES.indexOf(side)]).join('·'),
      굵기: thickness.size === 1 ? String(round([...thickness][0])) : widths.map(round).join('/'),
      길이: used.length === 4 ? '둘레' : String(round(/Top|Bottom/.test(used[0]) ? rect.width : rect.height)),
      색: [...new Set(used.map((side) => hexOf(style[`border${side}Color`])))].join(' + '),
    };
  }

  function thinValues(width, height, color) {
    return {
      '있고 없음': '있음',
      '어느 변': width >= height ? '가로' : '세로',
      굵기: String(round(Math.min(width, height))),
      길이: String(round(Math.max(width, height))),
      색: color,
    };
  }

  function textValues(element, style, text = textOf(element)) {
    const isPlaceholder = 'placeholder' in element && !element.value && element.placeholder;
    const color = isPlaceholder ? getComputedStyle(element, '::placeholder').color : style.webkitTextFillColor || style.color;
    const lineHeight = style.lineHeight === 'normal' ? '자동' : round(style.lineHeight);
    const spacing = style.letterSpacing === 'normal' ? '' : `, 자간 ${Number(parseFloat(style.letterSpacing).toFixed(2))}`;

    return {
      갈래: text,
      문구: text,
      글꼴: `${round(style.fontSize)}/${lineHeight} ${style.fontWeight} (${style.fontFamily.split(',')[0].replace(/["']/g, '')}${spacing})`,
      색: hexOf(color) || '없음',
      정렬: TEXT_ALIGNMENTS[style.textAlign] || style.textAlign,
    };
  }

  // 감싼 요소가 아니라 안쪽 도형에 실제로 칠해지는 색
  function drawnColors(svg) {
    const colors = [...svg.querySelectorAll(SHAPES)]
      .filter((shape) => !shape.closest('defs,clipPath,mask,symbol'))
      .flatMap((shape) => {
        const style = getComputedStyle(shape);
        const opacity = parseFloat(style.opacity);
        const stroke = parseFloat(style.strokeWidth) > 0 ? hexOf(style.stroke, opacity * parseFloat(style.strokeOpacity)) : '';

        return style.display === 'none' || style.visibility === 'hidden' ? [] : [hexOf(style.fill, opacity * parseFloat(style.fillOpacity)), stroke];
      });

    return [...new Set(colors.filter(Boolean))].sort().join(' + ') || '없음';
  }

  const fileName = (url) => (url || '').split(/[?#]/)[0].split('/').pop().replace(/\.\w+$/, '').slice(0, 60);

  function iconName(element) {
    const holders = [element, parentOf(element)].filter(Boolean);
    const classes = holders.map((holder) => holder.getAttribute('class') || '').join(' ');
    const fromClass = classes.match(/(?:^|\s)(?:icon|ico|lucide|tabler-icon|fa)-([\w-]+)/)?.[1];
    const fromUse = element.querySelector?.('use')?.getAttribute('href')?.split('#')[1];
    const fromData = holders.map((holder) => holder.getAttribute('data-icon') || holder.getAttribute('data-icon-name')).find(Boolean);
    const path = element.querySelector?.('path')?.getAttribute('d');

    return fromData || fromUse || fromClass || element.querySelector?.('title')?.textContent || (path ? `이름 없음 d=${path.slice(0, 24)}` : '이름 없음');
  }

  function pressedResult(element) {
    if (element.tagName === 'A' && element.hasAttribute('href')) {
      return element.target === '_blank' ? '새 창' : '같은 창';
    }

    return { menu: '메뉴', true: '메뉴', listbox: '메뉴', dialog: '모달' }[element.getAttribute('aria-haspopup')] || '';
  }

  function pressableValues(element, style, rect, origin) {
    let textStyle = null;
    walk(element, (inner, innerStyle) => {
      textStyle ??= textOf(inner) ? innerStyle : null;
    });
    const role = element.getAttribute('role') || element.tagName.toLowerCase();
    const variant = ['data-variant', 'data-size', 'data-state', 'type'].map((name) => element.getAttribute(name)).filter(Boolean);

    return {
      부품: [role, ...variant].join(' · '),
      배경: backgroundOf(style),
      글자색: textStyle ? hexOf(textStyle.color) : '글자 없음',
      자리: `${round(rect.x - origin.x)},${round(rect.y - origin.y)}`,
      누르면: pressedResult(element),
      '올렸을 때': '',
    };
  }

  function isPressable(element, style) {
    const parent = parentOf(element);
    const startsPointer = style.cursor === 'pointer' && parent && getComputedStyle(parent).cursor !== 'pointer';

    return element.matches(PRESSABLE) || startsPointer;
  }

  function hasArrow(element) {
    const isArrow = (candidate) => candidate.matches('[data-popper-arrow],[data-arrow],[class*=arrow i],[class*=caret i],svg');
    const pseudo = ['::before', '::after'].some((name) => isDrawnPseudo(getComputedStyle(element, name)));
    let found = pseudo;
    walk(element, (inner) => {
      found ||= inner !== element && isArrow(inner);
    });

    return found;
  }

  const isDrawnPseudo = (style) => !['none', 'normal'].includes(style.content) && style.display !== 'none';

  // ::before · ::after 로 그린 선과 글자
  function pseudoKinds(element) {
    return ['::before', '::after'].flatMap((name) => {
      const style = getComputedStyle(element, name);

      if (!isDrawnPseudo(style)) {
        return [];
      }

      const width = parseFloat(style.width) || 0;
      const height = parseFloat(style.height) || 0;
      const background = hexOf(style.backgroundColor);
      const text = oneLine(style.content.replace(/^"|"$/g, ''));

      if (SIDES.some((side) => borderWidth(style, side) > 0)) {
        return [[name, '선', borderValues(style, { width, height })]];
      }

      if (background && width && height && Math.min(width, height) <= LINE_MAX) {
        return [[name, '선', thinValues(width, height, background)]];
      }

      return text ? [[name, '글자', textValues(element, style, text)]] : [];
    });
  }

  // 요소 하나가 여러 종류일 수 있다. [이름 꼬리, 종류, 항목 값] 목록을 낸다
  function describe(element, style, rect, origin) {
    const tag = element.tagName.toLowerCase();
    const isSmall = Math.max(rect.width, rect.height) <= ICON_MAX;
    const mask = style.maskImage || style.webkitMaskImage || 'none';

    if (tag === 'svg') {
      return isSmall
        ? [['', '아이콘', { 이름: iconName(element), 크기: sizeOf(rect), 색: drawnColors(element) }]]
        : [['', '이미지', { '있고 없음': '있음', 크기: sizeOf(rect), 모서리: radiusOf(style, rect), '채우는 방식': '' }]];
    }

    if (mask !== 'none' && isSmall) {
      return [['', '아이콘', { 이름: fileName(mask.match(/url\("?([^")]+)/)?.[1]) || iconName(element), 크기: sizeOf(rect), 색: backgroundOf(style) }]];
    }

    if (tag === 'img' && isSmall && /\.svg|image\/svg/.test(element.currentSrc || element.src)) {
      return [['', '아이콘', { 이름: element.getAttribute('data-icon') || (element.src.startsWith('data:') ? element.alt : fileName(element.src)), 크기: sizeOf(rect), 색: '' }]];
    }

    const kinds = [];
    const isTooltip = element.getAttribute('role') === 'tooltip';
    const hasImage = ['img', 'video', 'canvas'].includes(tag) || /url\(/.test(style.backgroundImage);
    const hasBorder = SIDES.some((side) => borderWidth(style, side) > 0);
    const isThin = !hasBorder && Math.min(rect.width, rect.height) <= LINE_MAX && hexOf(style.backgroundColor) && !deepText(element);

    if (isThin) {
      return [['', '선', thinValues(rect.width, rect.height, hexOf(style.backgroundColor))]];
    }

    if (isTooltip) {
      let textHolder = element;
      walk(element, (inner) => {
        textHolder = textOf(textHolder) ? textHolder : inner;
      });
      kinds.push(['', '툴팁', { ...textValues(textHolder, getComputedStyle(textHolder), deepText(element)), 화살표: hasArrow(element) ? '있음' : '없음', 크기: sizeOf(rect) }]);
    } else if (isPressable(element, style)) {
      kinds.push(['', '누르는 것', pressableValues(element, style, rect, origin)]);
    }

    if (hasImage) {
      const fit = tag === 'div' || /url\(/.test(style.backgroundImage) ? style.backgroundSize : style.objectFit;
      kinds.push(['', '이미지', { '있고 없음': '있음', 크기: sizeOf(rect), 모서리: radiusOf(style, rect), '채우는 방식': IMAGE_FITS[fit] || fit }]);
    } else if (kinds.length || isBox(element, style)) {
      kinds.push(['', '상자', boxValues(element, style, rect)]);
    }

    if (hasBorder) {
      kinds.push(['', '선', borderValues(style, rect)]);
    }

    if (textOf(element) && !isTooltip) {
      kinds.push(['', '글자', textValues(element, style)]);
    }

    return [...kinds, ...pseudoKinds(element)];
  }

  function isBox(element, style) {
    const hasPadding = SIDES.some((side) => parseFloat(style[`padding${side}`]) > 0);
    const isLaidOut = /flex|grid/.test(style.display) && laidOutChildren(element).length > 1;

    return backgroundOf(style) !== '없음' || style.boxShadow !== 'none' || hasPadding || isLaidOut || hasFrame(style);
  }

  function labelOf(element) {
    const label = element.getAttribute('aria-label') || textOf(element) || element.getAttribute('alt') || (element.matches(PRESSABLE) ? deepText(element) : '');

    return oneLine(label).slice(0, 30) || (element.tagName.toLowerCase() === 'svg' ? `아이콘 ${iconName(element).slice(0, 24)}` : element.tagName.toLowerCase());
  }

  // ---------- 줄 만들기 ----------

  function timestamp() {
    const now = new Date();
    const pad = (value) => String(value).padStart(2, '0');

    return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())} ${pad(now.getHours())}:${pad(now.getMinutes())}`;
  }

  function toTable(rows, options, notes = []) {
    const numbered = rows.map((row, index) => ({ ...row, 번호: (options.start || 1) + index, '읽은 때': options.at || timestamp() }));
    const lines = numbered.map((row) => COLUMNS.map((column) => oneLine(row[column])).join('\t'));

    return [COLUMNS.join('\t'), ...lines, ...notes].join('\n');
  }

  // 들어갈 수 없는 자리
  function unreadableNote(element, rect, root) {
    const isClosedHost = element.tagName.includes('-') && !element.shadowRoot && !element.childNodes.length;
    const isForeignFrame = element.tagName === 'IFRAME';

    return (isClosedHost || isForeignFrame) && rect.width > 0 ? [`# 못 읽음: ${pathOf(element, root)} ${sizeOf(rect)} — 안을 볼 수 없다. 따로 잰다`] : [];
  }

  function elements(options = {}) {
    const root = findRoot(options.root);
    const origin = root.getBoundingClientRect();
    const usedNames = new Map();
    const rows = [];
    const notes = [];

    walk(root, (element, style) => {
      const rect = style.display === 'contents' ? textRect(element) : element.getBoundingClientRect();
      notes.push(...unreadableNote(element, rect, root));

      if (!isShown(element, style, rect)) {
        return;
      }

      const kinds = describe(element, style, rect, origin);

      if (!kinds.length) {
        return;
      }

      const base = labelOf(element);
      const count = (usedNames.get(base) || 0) + 1;
      const name = count > 1 ? `${base} (${count})` : base;
      usedNames.set(base, count);

      for (const [suffix, kind, values] of kinds) {
        for (const item of Object.keys(values)) {
          if (kind === '툴팁' && ['갈래', '색'].includes(item)) {
            continue;
          }

          rows.push({ 부분: '대조', '프레임 · 조건': options.frame || '', 요소: name + (suffix && ` ${suffix}`), 종류: kind, 항목: item, '화면 값': values[item], 근거: `\`${pathOf(element, root)}${suffix}\`` });
        }
      }
    });

    return toTable(rows, options, notes);
  }

  // ---------- 동작 확인 ----------

  function clippingBounds(element, root) {
    let current = parentOf(element);

    while (current && current !== root) {
      const overflow = getComputedStyle(current).overflowX;

      if (overflow !== 'visible') {
        return { rect: current.getBoundingClientRect(), isScrollable: /auto|scroll/.test(overflow) };
      }

      current = parentOf(current);
    }

    return { rect: root.getBoundingClientRect(), isScrollable: /auto|scroll/.test(getComputedStyle(root).overflowX) };
  }

  // 담은 상자 밖으로 나간 폭. 가로로 굴릴 수 있는 자리 안과 줄임표로 자른 글자는 넘침이 아니다
  function overflowWidth(element, style, root) {
    const ownOverflow = textOf(element) && style.display !== 'inline' && style.overflowX === 'visible' ? element.scrollWidth - element.clientWidth : 0;

    if (element === root || style.position === 'fixed') {
      return ownOverflow;
    }

    const { rect: bounds, isScrollable } = clippingBounds(element, root);
    const rect = element.getBoundingClientRect();

    return isScrollable ? 0 : Math.max(ownOverflow, rect.right - bounds.right, bounds.left - rect.left);
  }

  function findOverflows(root) {
    const found = [];

    walk(root, (element, style) => {
      const rect = element.getBoundingClientRect();
      const isInside = found.some(([outer]) => isWithin(element, outer));

      if (!isShown(element, style, rect) || isInside) {
        return;
      }

      const width = overflowWidth(element, style, root);

      if (width >= 1) {
        found.push([element, `${round(width)}px`]);
      }
    });

    return found;
  }

  function isWithin(element, outer) {
    let current = element;

    while (current && current !== outer) {
      current = parentOf(current);
    }

    return current === outer;
  }

  function isFloating(element, root) {
    let current = element;

    while (current && current !== root) {
      if (/absolute|fixed|sticky/.test(getComputedStyle(current).position)) {
        return true;
      }

      current = parentOf(current);
    }

    return false;
  }

  // 글자 · 아이콘 · 이미지끼리 2px 넘게 겹친 것. 일부러 띄운 것 (absolute · fixed · sticky) 은 뺀다
  function findOverlaps(root) {
    const leaves = [];

    walk(root, (element, style) => {
      const isLeaf = textOf(element) || /^(svg|img|input)$/i.test(element.tagName);
      const rect = textRect(element);

      if (isLeaf && isShown(element, style, rect) && !isFloating(element, root)) {
        leaves.push([element, rect]);
      }
    });

    return leaves.flatMap(([element, rect], index) => leaves.slice(index + 1)
      .filter(([other, otherRect]) => {
        const width = Math.min(rect.right, otherRect.right) - Math.max(rect.left, otherRect.left);
        const height = Math.min(rect.bottom, otherRect.bottom) - Math.max(rect.top, otherRect.top);

        return Math.min(width, height) > 2 && !isWithin(other, element) && !isWithin(element, other);
      })
      .map(([other]) => [element, `「${labelOf(other)}」 과 겹침`]));
  }

  function findBrokenWords(root) {
    const found = [];

    walk(root, (element) => {
      const broken = ownTextNodes(element).flatMap((node) => [...node.textContent.matchAll(/\S+/g)]
        .filter((word) => {
          const range = document.createRange();
          range.setStart(node, word.index);
          range.setEnd(node, word.index + word[0].length);

          return new Set([...range.getClientRects()].filter((rect) => rect.width > 0).map((rect) => Math.round(rect.top))).size > 1;
        })
        .map((word) => word[0]));

      if (broken.length) {
        found.push([element, broken.slice(0, 3).join(' · ')]);
      }
    });

    return found;
  }

  function findPressables(root) {
    const found = [];
    walk(root, (element, style) => {
      if (isPressable(element, style) && isShown(element, style, element.getBoundingClientRect())) {
        found.push(element);
      }
    });

    return found;
  }

  // 누르는 요소와 그 안의 잎 요소 가운데 손 모양이 아닌 것. 글을 쓰는 칸과 못 누르는 것은 뺀다
  function findWrongCursors(pressables) {
    const usable = pressables.filter((element) => !element.matches(':disabled,[aria-disabled=true],textarea,input:not([type=checkbox]):not([type=radio]):not([type=button]):not([type=submit])'));

    return usable.flatMap((element) => {
      const wrong = [];
      walk(element, (inner, style) => {
        if (style.cursor !== 'pointer') {
          wrong.push([inner, style.cursor]);
        }
      });

      return wrong.slice(0, 1);
    });
  }

  function findFocusRings(pressables) {
    return pressables
      .filter((element) => element.getRootNode().activeElement === element)
      .map((element) => [element, getComputedStyle(element)])
      .filter(([, style]) => style.outlineStyle !== 'none' && parseFloat(style.outlineWidth) > 0)
      .map(([element, style]) => [element, `${style.outlineStyle === 'auto' ? '브라우저 기본 ' : ''}${style.outlineWidth} ${hexOf(style.outlineColor)}`]);
  }

  function behavior(options = {}) {
    const root = findRoot(options.root);
    const pressables = findPressables(root);
    const checks = [
      ['넘침', '0 (기대 5)', '0', findOverflows(root)],
      ['겹침', '0 (기대 5)', '0', findOverlaps(root)],
      ['낱말 꺾임', '0 (기대 5)', '0', findBrokenWords(root)],
      ['커서', 'pointer (기대 3)', 'pointer', findWrongCursors(pressables)],
      ['초점 테두리', '없음 (기대 3)', '없음', findFocusRings(pressables)],
    ];
    const rows = checks.flatMap(([item, expected, clean, found]) => (found.length ? found : [[root, clean]]).map(([element, value]) => ({
      부분: '동작', '프레임 · 조건': options.frame || `폭 ${innerWidth}`, 요소: labelOf(element), 종류: '—', 항목: item, '기준 값': expected, '화면 값': value, 근거: `\`${pathOf(element, root)}\``,
    })));

    return toTable(rows, options);
  }

  function centerOf(text, order = 0) {
    const element = findAll('*').filter((candidate) => textOf(candidate) === text)[order];

    if (!element) {
      throw new Error(`글자 「${text}」 이 있는 요소를 찾지 못했다`);
    }

    element.scrollIntoView({ block: 'center' });
    const rect = element.getBoundingClientRect();

    return [rect.x + rect.width / 2, rect.y + rect.height / 2];
  }

  globalThis.screenMeasure = { elements, behavior, centerOf };
})();

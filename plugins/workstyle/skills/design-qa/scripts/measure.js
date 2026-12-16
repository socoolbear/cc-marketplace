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
// 끝의 `# 빌드` 줄은 불러온 스크립트의 이름이다. 빌드마다 이름이 바뀌는 앱에서만 나오고, check-result --raw 가 출력끼리 견준다.
// 같은 페이지의 다른 앱도 함께 나온다 — 재는 앱은 check-result --app 으로 고른다.
// 맨 끝의 `# 도구` 줄은 실행된 이 파일의 글에서 셈한 표시다. 스킬 판을 바꾼 뒤에도 옛 글을 쓰고 있으면 check-result --raw 가 알린다.
(function measureScreen() {
  const COLUMNS = ['번호', '부분', '프레임 · 조건', '요소', '종류', '항목', '기준 값', '화면 값', '판정', '근거', '읽은 때'];
  const ICON_MAX = 48;
  const LINE_MAX = 2;
  const SIDES = ['Top', 'Right', 'Bottom', 'Left'];
  const SIDE_NAMES = ['위', '오른쪽', '아래', '왼쪽'];
  const PRESSABLE = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[onclick],[role=button],[role=link],[role=tab],[role=menuitem],[role=menuitemcheckbox],[role=menuitemradio],[role=option],[role=checkbox],[role=radio],[role=switch],[role=combobox]';
  const SHAPES = 'path,circle,ellipse,rect,line,polyline,polygon,use,text';
  const SKIPPED = ['STYLE', 'SCRIPT', 'TEMPLATE', 'NOSCRIPT', 'HEAD', 'META', 'LINK'];
  const ALIGNMENTS = { 'flex-start': '시작', start: '시작', 'flow-start': '시작', 'self-start': '시작', left: '시작', normal: '시작', stretch: '시작', center: '가운데', 'flex-end': '끝', end: '끝', 'flow-end': '끝', 'self-end': '끝', right: '끝', 'space-between': '양 끝', 'space-around': '양 끝', 'space-evenly': '양 끝', baseline: '글자 기준선' };
  const TEXT_ALIGNMENTS = { start: '왼쪽', left: '왼쪽', '-webkit-left': '왼쪽', center: '가운데', '-webkit-center': '가운데', end: '오른쪽', right: '오른쪽', '-webkit-right': '오른쪽', justify: '양 끝' };
  const IMAGE_FITS = { cover: '채움', contain: '맞춤', fill: '늘림', none: '원래 크기', 'scale-down': '맞춤', auto: '원래 크기' };
  const EDGE_SHAPES = { solid: '실선', dashed: '파선', dotted: '점선', double: '겹선' };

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
    const alpha = Number((ownAlpha * opacity).toFixed(2));

    if (alpha === 0) {
      return '';
    }

    const hex = [red, green, blue].map((channel) => Math.round(channel).toString(16).padStart(2, '0')).join('');

    return `#${hex}${alpha < 1 ? `@${alpha}` : ''}`;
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

  // 글자가 차지한 줄. 가장자리와 첫 줄의 가운데 높이, 줄 수를 낸다. 잘려서 안 보이는 부분은 뺀다
  function textLines(element, style) {
    const box = element.getBoundingClientRect();
    const nodes = ownTextNodes(element);

    if (!nodes.length) {
      const inset = (side) => parseFloat(style[`border${side}Width`]) + parseFloat(style[`padding${side}`]);
      const isMultiline = element.tagName === 'TEXTAREA';
      const middle = isMultiline ? box.top + inset('Top') + (parseFloat(style.lineHeight) || 0) / 2 : (box.top + box.bottom) / 2;
      return { left: box.left + inset('Left'), right: box.right - inset('Right'), middle, count: 1 };
    }

    const isClipped = style.overflowX !== 'visible';
    const rects = nodes.flatMap((node) => {
      const range = document.createRange();
      range.selectNodeContents(node);
      return [...range.getClientRects()];
    }).filter((rect) => rect.width > 0 && !(isClipped && rect.top >= box.bottom - 1)).sort((first, second) => first.top - second.top);

    if (!rects.length) {
      return { left: box.left, right: box.right, middle: (box.top + box.bottom) / 2, count: 1 };
    }

    const lines = rects.filter((rect, index) => index === 0 || rect.top > rects[index - 1].top + rect.height / 2);
    const right = Math.max(...rects.map((rect) => rect.right));

    return { left: Math.min(...rects.map((rect) => rect.left)), right: isClipped ? Math.min(right, box.right) : right, middle: (rects[0].top + rects[0].bottom) / 2, count: lines.length };
  }

  const isShown = (element, style, rect) => style.visibility === 'visible' && rect.width > 0 && rect.height > 0 && !(rect.width <= 1 && rect.height <= 1);

  const isFocused = (element) => element.getRootNode().activeElement === element;

  // filter 값을 함수마다 나눈다. 괄호 안에 색의 괄호가 한 겹 더 있을 수 있다
  const filtersOf = (value) => (value || 'none').match(/[\w-]+\((?:[^()]|\([^()]*\))*\)/g) || [];
  const isDropShadow = (filter) => filter.startsWith('drop-shadow(');

  function readShadow(shadow) {
    const color = shadow.match(/[a-z-]+\([^)]*\)|#[0-9a-f]+/i)?.[0] || '';
    const [x = 0, y = 0, blur = 0, spread = 0] = shadow.replace(color, '').match(/-?[\d.]+px/g).map(parseFloat);

    return { x, y, blur, spread, color: hexOf(color), isInset: /inset/.test(shadow) };
  }

  // box-shadow 와 filter 의 drop-shadow(). drop-shadow 의 흐림은 표준편차이고 box-shadow 의 흐림은 그 두 배다 (filter-effects-1 · css-backgrounds-3 명세)
  function shadowsOf(style) {
    const boxShadows = style.boxShadow === 'none' ? [] : style.boxShadow.split(/,(?![^(]*\))/).map(readShadow);
    const dropShadows = filtersOf(style.filter).filter(isDropShadow).map((filter) => readShadow(filter.slice('drop-shadow('.length, -1)));

    return [...boxShadows, ...dropShadows.map((shadow) => ({ ...shadow, blur: shadow.blur * 2 }))].filter(({ color }) => color);
  }

  // 흐림 없이 테두리만 그리는 그림자 — 네 변을 두른 것과 안쪽의 한 변
  function isLineShadow({ x, y, blur, spread, isInset }) {
    const isRing = !x && !y && spread > 0;
    const isOneSide = isInset && !spread && !x !== !y;

    return !blur && (isRing || isOneSide);
  }

  function shadowWidth({ x, y, spread }, side) {
    return spread || { Top: y, Right: -x, Bottom: -y, Left: x }[side];
  }

  // 테두리로 그린 outline. 초점이 있을 때의 것은 초점 테두리라 선이 아니다
  function outlineOf(element, style) {
    const outline = { width: parseFloat(style.outlineWidth) || 0, color: hexOf(style.outlineColor), shape: shapeOf(style.outlineStyle) };
    const isFocusRing = style.outlineStyle === 'auto' || isFocused(element);
    const isOutlined = style.outlineStyle !== 'none' && outline.width > 0 && outline.color;

    return isOutlined && !isFocusRing ? outline : null;
  }

  // 변마다 선으로 내는 그림자 하나 (앞의 것). border 나 outline 이 선이면 없다. figma-read 의 lineShadowsOf 와 같은 규칙이다
  function lineShadowsOf(element, style, shadows) {
    if (hasBorder(style) || outlineOf(element, style)) {
      return [];
    }

    return SIDES.map((side) => shadows.filter(isLineShadow).find((shadow) => shadowWidth(shadow, side) > 0));
  }

  // 네 변의 선. border 가 없으면 outline, 그것도 없으면 그림자로 그린 것을 본다
  function edgesOf(element, style) {
    if (hasBorder(style)) {
      return SIDES.map((side) => ({ width: borderWidth(style, side), color: hexOf(style[`border${side}Color`]), shape: shapeOf(style[`border${side}Style`]) }));
    }

    const outline = outlineOf(element, style);
    const shadows = lineShadowsOf(element, style, shadowsOf(style));

    return SIDES.map((side, index) => {
      const shadow = shadows[index];
      return outline || (shadow ? { width: shadowWidth(shadow, side), color: shadow.color, shape: EDGE_SHAPES.solid } : { width: 0, color: '' });
    });
  }

  const shapeOf = (lineStyle) => EDGE_SHAPES[lineStyle] || lineStyle;
  const hasBorder = (style) => SIDES.some((side) => borderWidth(style, side) > 0);
  const isDrawnEdge = ({ width }) => width > 0;

  function hasFrame(element, style) {
    return style.borderTopLeftRadius !== '0px' || style.boxShadow !== 'none' || edgesOf(element, style).some(isDrawnEdge);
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

    while (box && !hasFrame(box, getComputedStyle(box))) {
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

  // 이미지는 둥글지 않아도 같은 자리의 부모가 넘친 것을 자르면 부모의 모서리로 보인다
  function imageRadius(element, style, rect) {
    const own = radiusOf(style, rect);

    if (own !== '0') {
      return { value: own, note: '' };
    }

    const isSamePlace = (other) => ['left', 'top', 'width', 'height'].every((side) => Math.abs(other[side] - rect[side]) < 0.5);

    for (let parent = parentOf(element); parent; parent = parentOf(parent)) {
      const parentStyle = getComputedStyle(parent);
      const parentRect = parent.getBoundingClientRect();

      if (/^(inline|contents)$/.test(parentStyle.display)) {
        continue;
      }

      if (!isSamePlace(parentRect)) {
        break;
      }

      const radius = radiusOf(parentStyle, parentRect);

      if (parentStyle.overflowX !== 'visible' && radius !== '0') {
        return { value: radius, note: ` · 모서리는 같은 자리에서 자르는 부모 (${parent.tagName.toLowerCase()}) 의 값` };
      }
    }

    return { value: own, note: '' };
  }

  function describeImage(element, style, rect, place, fit) {
    const corner = imageRadius(element, style, rect);

    return ['', '이미지', { '있고 없음': '있음', 크기: sizeOf(rect), 모서리: corner.value, 자리: place, '채우는 방식': fit, 그림자: shadowOf(element, style) }, { 모서리: corner.note }];
  }

  // 「x y 흐림 번짐 색」. 선으로 낸 그림자는 뺀다
  function shadowOf(element, style) {
    const shadows = shadowsOf(style);
    const lines = lineShadowsOf(element, style, shadows);
    const values = shadows
      .filter((shadow) => !lines.includes(shadow))
      .map(({ x, y, blur, spread, color, isInset }) => `${isInset ? '안쪽 ' : ''}${[x, y, blur, spread].map(round).join(' ')} ${color}`);

    return values.sort().join(' | ') || '없음';
  }

  // blur() 는 px 만 적는다. 다른 필터가 섞였으면 괄호 없이 덧붙인다 (결과표에서 괄호 안은 시안의 이름이다)
  function blurOf(filters) {
    const values = filters.map((filter) => (filter.startsWith('blur(') ? String(round(filter.slice(5))) : oneLine(filter.replace(/[()]/g, ' '))));

    return values.filter((value) => value !== '0').join(' + ') || '없음';
  }

  const backdropBlurOf = (style) => blurOf(filtersOf(style.backdropFilter || style.webkitBackdropFilter));
  const layerBlurOf = (style) => blurOf(filtersOf(style.filter).filter((filter) => !isDropShadow(filter)));

  function opacityOf(style) {
    const percent = round(parseFloat(style.opacity) * 100);

    return percent === 100 ? '없음' : `${percent}%`;
  }

  // 안에 든 것까지 통째로 먹는 모양
  const hasWholeEffect = (style) => opacityOf(style) !== '없음' || layerBlurOf(style) !== '없음';

  // 투명도와 레이어 흐림은 안에 든 것에도 먹지만 준 요소에서만 낸다.
  // 시안에서는 상자와 글자가 다른 레이어라, 한 요소가 둘 다이면 어느 쪽과도 견줄 수 있게 한 번씩 적는다
  function addWholeEffects(kinds, style, suffix = '') {
    const effects = { 투명도: opacityOf(style), '레이어 흐림': layerBlurOf(style) };
    const own = kinds.filter(([tail, kind]) => tail === suffix && kind !== '목록');
    const holders = [own.find(([, kind]) => kind !== '글자'), own.find(([, kind]) => kind === '글자')];

    return kinds.map((entry) => {
      const [tail, kind, values, remarks] = entry;

      return holders.includes(entry) ? [tail, kind, { ...values, ...effects }, remarks] : entry;
    });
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
      return undefined;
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

  // root 의 왼쪽 위에서 잰 자리. 시안이 어느 끝을 기준으로 삼는지 모르므로 세 끝을 다 낸다
  function placeOf({ left, right, height, heightName }, origin) {
    const parts = [['왼쪽', left - origin.x], ['가운데', (left + right) / 2 - origin.x], ['오른쪽', right - origin.x], [heightName, height - origin.y]];

    return parts.map(([name, value]) => `${name} ${round(value)}`).join(' · ');
  }

  const boxPlace = (rect, origin) => placeOf({ left: rect.left, right: rect.right, height: rect.top, heightName: '위' }, origin);

  function boxValues(element, style, rect, origin) {
    return {
      크기: sizeOf(rect),
      '안쪽 여백': SIDES.map((side) => round(style[`padding${side}`])).join('/'),
      '사이 간격': gapOf(element, style),
      모서리: radiusOf(style, rect),
      그림자: shadowOf(element, style),
      '배경 흐림': backdropBlurOf(style),
      배경: backgroundOf(style),
      정렬: alignmentOf(style),
      자리: boxPlace(rect, origin),
    };
  }

  // 한 변만 그은 선이 놓인 곳. 시안이 같은 선을 칸막이 도형으로 그렸을 때 자리로 견준다
  function edgePlace(edges, rect, origin) {
    const [side, ...others] = SIDES.filter((_, index) => isDrawnEdge(edges[index]));

    if (others.length) {
      return undefined;
    }

    const { width } = edges[SIDES.indexOf(side)];
    const left = side === 'Right' ? rect.right - width : rect.left;
    const right = side === 'Left' ? rect.left + width : rect.right;
    const top = side === 'Bottom' ? rect.bottom - width : rect.top;

    return boxPlace({ left, right, top }, origin);
  }

  // rect 의 자리를 모르면 (가상 요소) origin 을 주지 않는다
  function edgeValues(edges, rect, origin) {
    const widths = edges.map(({ width }) => width);
    const used = SIDES.filter((_, index) => widths[index] > 0);
    const thickness = new Set(widths.filter((width) => width > 0));

    return {
      '있고 없음': '있음',
      '어느 변': used.length === 4 ? '네 변' : used.map((side) => SIDE_NAMES[SIDES.indexOf(side)]).join('·'),
      굵기: thickness.size === 1 ? String(round([...thickness][0])) : widths.map(round).join('/'),
      길이: used.length === 4 ? '둘레' : String(round(/Top|Bottom/.test(used[0]) ? rect.width : rect.height)),
      색: [...new Set(edges.filter(isDrawnEdge).map(({ color }) => color))].join(' + '),
      모양: [...new Set(edges.filter(isDrawnEdge).map(({ shape }) => shape))].join(' + '),
      자리: origin && edgePlace(edges, rect, origin),
    };
  }

  function thinValues(width, height, color) {
    return {
      '있고 없음': '있음',
      '어느 변': width >= height ? '가로' : '세로',
      굵기: String(round(Math.min(width, height))),
      길이: String(round(Math.max(width, height))),
      색: color,
      모양: EDGE_SHAPES.solid,
    };
  }

  function textPlace(element, style, origin) {
    const { left, right, middle, count } = textLines(element, style);

    return { 자리: placeOf({ left, right, height: middle, heightName: '첫 줄' }, origin), '줄 수': count > 1 ? String(count) : undefined };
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
      글자색: textStyle ? hexOf(textStyle.color) || '없음' : '글자 없음',
      자리: boxPlace(rect, origin),
      크기: sizeOf(rect),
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

  const isDrawnPseudo = (style) => !['none', 'normal'].includes(style.content) && style.display !== 'none' && style.opacity !== '0';

  const isPlacedFromHost = (style, hostStyle) => style.position === 'absolute' && hostStyle.position !== 'static' && style.transform === 'none';

  // 가상 요소는 자리를 바로 잴 수 없다. 요소를 기준으로 띄운 것만 스타일로 셈한다
  function pseudoRect(style, hostStyle, host) {
    if (!isPlacedFromHost(style, hostStyle)) {
      return null;
    }

    const pixels = (value) => parseFloat(value) || 0;
    const offsetOf = (side) => pixels(hostStyle[`border${side}Width`]) + pixels(style[side.toLowerCase()]) + pixels(style[`margin${side}`]);
    const [left, top] = [host.left + offsetOf('Left'), host.top + offsetOf('Top')];

    return { left, top, right: left + pixels(style.width), bottom: top + pixels(style.height) };
  }

  // 요소의 한 변에 붙여 끝까지 그은 선이면 그 변
  function attachedSide(line, host) {
    const opposites = { Top: 'Bottom', Right: 'Left', Bottom: 'Top', Left: 'Right' };
    const isAligned = (side) => Math.abs(line[side.toLowerCase()] - host[side.toLowerCase()]) < 0.5;

    return SIDES.find((side) => SIDES.filter((other) => other !== opposites[side]).every(isAligned));
  }

  // 요소의 변에 붙은 선은 그 변의 테두리와 같은 값으로, 나머지는 칸막이로 낸다
  function pseudoLine(style, hostStyle, host, origin, color) {
    const line = pseudoRect(style, hostStyle, host);
    const side = line && attachedSide(line, host);
    const [width, height] = [parseFloat(style.width), parseFloat(style.height)];

    if (!side) {
      return { ...thinValues(width, height, color), 자리: line ? boxPlace(line, origin) : undefined };
    }

    const edges = SIDES.map((other) => (other === side ? { width: Math.min(width, height), color, shape: EDGE_SHAPES.solid } : { width: 0, color: '' }));

    return edgeValues(edges, host, origin);
  }

  // 가상 요소의 투명도는 줄을 따로 내지 않고 선의 색에 먹인다
  function fadeColor(color, style) {
    const [digits, alpha = 1] = color.split('@');

    return color && style.opacity !== '1' ? `${digits}@${Number((alpha * style.opacity).toFixed(2))}` : color;
  }

  // ::before · ::after 로 그린 선과 글자
  function pseudoKinds(element, hostStyle, host, origin) {
    return ['::before', '::after'].flatMap((name) => {
      const style = getComputedStyle(element, name);

      if (!isDrawnPseudo(style)) {
        return [];
      }

      const width = parseFloat(style.width) || 0;
      const height = parseFloat(style.height) || 0;
      const background = fadeColor(hexOf(style.backgroundColor), style);
      const text = oneLine(style.content.replace(/^"|"$/g, ''));
      const edges = edgesOf(element, style).map((edge) => ({ ...edge, color: fadeColor(edge.color, style) }));
      const isThin = width && height && Math.min(width, height) <= LINE_MAX;

      if (edges.some(isDrawnEdge)) {
        return [[name, '선', edgeValues(edges, { width, height })]];
      }

      if (background && isThin) {
        return [[name, '선', pseudoLine(style, hostStyle, host, origin, background)]];
      }

      return text ? addWholeEffects([[name, '글자', textValues(element, style, text)]], style, name) : [];
    });
  }

  // 요소 하나가 여러 종류일 수 있다. [이름 꼬리, 종류, 항목 값, 항목마다 근거에 덧붙일 글] 목록을 낸다
  function describe(element, style, rect, origin) {
    const tag = element.tagName.toLowerCase();
    const isSmall = Math.max(rect.width, rect.height) <= ICON_MAX;
    const place = boxPlace(rect, origin);
    const mask = style.maskImage || style.webkitMaskImage || 'none';

    if (tag === 'svg') {
      return isSmall
        ? [['', '아이콘', { 이름: iconName(element), 크기: sizeOf(rect), 자리: place, 색: drawnColors(element) }]]
        : [describeImage(element, style, rect, place)];
    }

    if (mask !== 'none' && isSmall) {
      return [['', '아이콘', { 이름: fileName(mask.match(/url\("?([^")]+)/)?.[1]) || iconName(element), 크기: sizeOf(rect), 자리: place, 색: backgroundOf(style) }]];
    }

    if (tag === 'img' && isSmall && /\.svg|image\/svg/.test(element.currentSrc || element.src)) {
      return [['', '아이콘', { 이름: element.getAttribute('data-icon') || (element.src.startsWith('data:') ? element.alt : fileName(element.src)), 크기: sizeOf(rect), 자리: place, 색: '' }]];
    }

    const kinds = [];
    const isTooltip = element.getAttribute('role') === 'tooltip';
    const hasImage = ['img', 'video', 'canvas'].includes(tag) || /url\(/.test(style.backgroundImage);
    const edges = edgesOf(element, style);
    const isEdged = edges.some(isDrawnEdge);
    // 모양 없는 감싸개도 안에 든 것을 통째로 비치거나 흐리게 하면 상자로 낸다
    const isFadedHolder = hasWholeEffect(style) && !textOf(element);
    const isThin = !isEdged && Math.min(rect.width, rect.height) <= LINE_MAX && hexOf(style.backgroundColor) && !deepText(element);

    if (isThin) {
      return [['', '선', { ...thinValues(rect.width, rect.height, hexOf(style.backgroundColor)), 자리: place }]];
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
      kinds.push(describeImage(element, style, rect, place, IMAGE_FITS[fit] || fit));
    } else if (kinds.length || isEdged || hasLook(style) || isFadedHolder) {
      kinds.push(['', '상자', boxValues(element, style, rect, origin)]);
    }

    if (isEdged) {
      kinds.push(['', '선', edgeValues(edges, rect, origin)]);
    }

    if (isColumn(element)) {
      kinds.push(['', '칸', { 폭: String(round(rect.width)) }]);
    }

    const rows = listRowsOf(element).map((row) => row.getBoundingClientRect());

    if (rows.length) {
      kinds.push(['', '목록', { 건수: String(rows.length), '줄마다 위': rows.map(({ top }) => round(top - origin.y)).join('/'), 끝: String(round(rows[rows.length - 1].bottom - origin.y)) }]);
    }

    if (textOf(element) && !isTooltip) {
      kinds.push(['', '글자', { ...textValues(element, style), ...textPlace(element, style, origin) }]);
    }

    return [...kinds, ...pseudoKinds(element, style, rect, origin)];
  }

  // 배경 · 선 · 그림자 · 배경 흐림이 있는 것만 상자다. 없는 감싸개는 안에 그려지는 것의 자리로 본다
  const hasLook = (style) => backgroundOf(style) !== '없음' || shadowsOf(style).length > 0 || backdropBlurOf(style) !== '없음';

  const isInFlow = (element) => !/absolute|fixed/.test(getComputedStyle(element).position) && element.getBoundingClientRect().width > 0;

  // 한 줄을 나누는 것 (표의 칸)
  function isColumn(element) {
    const parent = parentOf(element);
    const style = parent && getComputedStyle(parent);

    return !!style && /flex|grid|table-row$/.test(style.display) && directionOf(style) === '가로' && laidOutChildren(parent).filter(isInFlow).length > 1;
  }

  function isDivider(element) {
    const { width, height } = element.getBoundingClientRect();

    return Math.min(width, height) <= LINE_MAX && !deepText(element);
  }

  // 같은 태그가 이어서 아래로 쌓인 것 가운데 가장 긴 묶음. 목록인지는 시안이 정하므로 (figma-read) 줄이지 않고 후보만 낸다
  function listRowsOf(element) {
    const runs = [];

    for (const child of laidOutChildren(element).filter((inner) => isInFlow(inner) && !isDivider(inner))) {
      const before = runs[runs.length - 1]?.[runs[runs.length - 1].length - 1];
      const isBelow = before?.tagName === child.tagName && child.getBoundingClientRect().top >= before.getBoundingClientRect().bottom - 1;

      if (isBelow) {
        runs[runs.length - 1].push(child);
      } else {
        runs.push([child]);
      }
    }

    const [longest] = runs.sort((first, second) => second.length - first.length);

    return longest?.length > 1 ? longest : [];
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

  // 파일 이름에 빌드마다 바뀌는 글자가 든 스크립트 (main-Kp7RtWz4.js · main.5e1d7c9a.js). check-result 의 BUILD_FILE 과 같다
  const BUILD_FILE = /^([a-z][a-z.~_-]*)[-.](\w{8,32}|[\w-]{8})(?:\.(?:min|chunk|bundle))?\.m?js$/i;
  const ENTRY_NAME = /(?:^|[^a-z])(?:main|index|app|entry|bundle|client|runtime|webpack|remoteentry)(?:[^a-z]|$)/i;

  // 대문자가 없으면 16진수거나 여덟 글자일 때만 빌드마다 바뀌는 글자로 본다. 낱말과 번호 (gallery12) · 판 번호와 낱말 (3-stable) 은 늘 같은 이름이다
  function isBuildMark(mark) {
    if (/[A-Z]/.test(mark)) {
      return true;
    }

    const isRandom = /^[\da-f]+$/.test(mark) || (mark.length === 8 && !/^\d+-[a-z]+$/.test(mark));

    return isRandom && /\d/.test(mark);
  }

  // 서버 이름과 물음표 뒤는 버리고, 글자로만 된 폴더 둘과 파일 이름만 남긴다 (주소에 든 토큰 · 번호를 적지 않는다)
  function buildName(address) {
    const segments = new URL(address, location.href).pathname.split('/');
    const file = segments.pop();
    const [, name, mark] = file.match(BUILD_FILE) || [];

    if (!name || !isBuildMark(mark)) {
      return null;
    }

    return { name, path: [...segments.filter(Boolean).slice(-2).map((folder) => (/^[a-z@][a-z._-]{0,30}$/i.test(folder) ? folder : '*')), file].join('/') };
  }

  // 나중에 불러온 조각은 연 창마다 달라 빼고, 문서에 적힌 스크립트와 앱의 첫 파일만 본다
  function buildNote() {
    const written = [...document.scripts].map(({ src }) => src).filter(Boolean).map(buildName);
    const loaded = performance.getEntriesByType('resource').map(({ name }) => buildName(name)).filter((build) => build && ENTRY_NAME.test(build.name));
    const paths = [...new Set([...written.filter(Boolean), ...loaded].map(({ path }) => path))].sort();

    return `# 빌드: ${paths.join(', ') || '알 수 없음 — 스크립트 이름에 빌드마다 바뀌는 글자가 없다. 빌드를 따로 확인해 적는다'}`;
  }

  // 이 파일을 고치면 저절로 바뀌는 표시. check-result 의 mark_of_measure 와 같은 셈이다
  function toolNote() {
    const mark = [...String(measureScreen)].reduce((sum, letter) => Math.imul(sum ^ letter.codePointAt(0), 0x01000193), 0x811c9dc5) >>> 0;

    return `# 도구: measure.js ${mark.toString(16).padStart(8, '0')}`;
  }

  function toTable(rows, options, notes = []) {
    const numbered = rows.map((row, index) => ({ ...row, 번호: (options.start || 1) + index, '읽은 때': options.at || timestamp() }));
    const lines = numbered.map((row) => COLUMNS.map((column) => oneLine(row[column])).join('\t'));

    return [COLUMNS.join('\t'), ...lines, ...notes, buildNote(), toolNote()].join('\n');
  }

  // 들어갈 수 없는 자리
  function unreadableNote(element, rect, root) {
    const isClosedHost = element.tagName.includes('-') && !element.shadowRoot && !element.childNodes.length;
    const isForeignFrame = element.tagName === 'IFRAME';

    return (isClosedHost || isForeignFrame) && rect.width > 0 ? [`# 못 읽음: ${pathOf(element, root)} ${sizeOf(rect)} — 안을 볼 수 없다. 따로 잰다`] : [];
  }

  // 초점이 있는 요소는 테두리 · 그림자가 초점 모양으로 재어진다. 초점 모양을 재는 때도 있으므로 빼지 않고 알리기만 한다
  function focusNote(root) {
    let focused = document.activeElement;

    while (focused?.shadowRoot?.activeElement) {
      focused = focused.shadowRoot.activeElement;
    }

    const isInRoot = focused && focused !== document.body && isWithin(focused, root);

    return isInRoot ? [`# 초점이 있음: ${pathOf(focused, root) || focused.tagName.toLowerCase()} — 테두리 · 그림자가 초점 모양일 수 있다. 기본 모양을 재는 것이면 초점을 빼고 다시 잰다`] : [];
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

      const kinds = addWholeEffects(describe(element, style, rect, origin), style);

      if (!kinds.length) {
        return;
      }

      const base = labelOf(element);
      const count = (usedNames.get(base) || 0) + 1;
      const name = count > 1 ? `${base} (${count})` : base;
      usedNames.set(base, count);

      for (const [suffix, kind, values, remarks] of kinds) {
        // 안의 요소가 이 자리로 시작하는지로 목록의 줄을 찾으므로 root 자신은 빈 자리로 적는다
        const path = kind === '목록' && element === root ? '' : pathOf(element, root) + suffix;

        for (const item of Object.keys(values)) {
          const isExtra = kind === '툴팁' && ['갈래', '색'].includes(item);

          if (values[item] === undefined || isExtra) {
            continue;
          }

          rows.push({ 부분: '대조', '프레임 · 조건': options.frame || '', 요소: name + (suffix && ` ${suffix}`), 종류: kind, 항목: item, '화면 값': values[item], 근거: `\`${path}\`${remarks?.[item] || ''}` });
        }
      }
    });

    return toTable(rows, options, [...focusNote(root), ...notes]);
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

  // 낱말의 폭과, 줄이 바뀐 자리마다 바로 앞 글자
  function readWord(node, word) {
    const letters = [];
    let index = word.index;

    for (const letter of word[0]) {
      const range = document.createRange();
      range.setStart(node, index);
      index += letter.length;
      range.setEnd(node, index);
      const rect = [...range.getClientRects()].find(({ width }) => width > 0);
      letters.push(...(rect ? [{ letter, rect }] : []));
    }

    const breaks = letters.slice(1).map((after, order) => [letters[order], after]).filter(([before, after]) => after.rect.top > before.rect.top + after.rect.height / 2);

    return { width: letters.reduce((sum, { rect }) => sum + rect.width, 0), breaks: breaks.map(([before]) => before.letter) };
  }

  function lineWidth(element) {
    let block = element;

    while (parentOf(block) && /^(inline|contents)$/.test(getComputedStyle(block).display)) {
      block = parentOf(block);
    }

    const style = getComputedStyle(block);

    return ['Left', 'Right'].reduce((width, side) => width - parseFloat(style[`padding${side}`]) - parseFloat(style[`border${side}Width`]), block.getBoundingClientRect().width);
  }

  // 한글이 든 낱말 (「3,000원」 포함) 은 어디서 꺾여도 잡는다. 영문 · 숫자는 한 줄에 들어가는데 꺾인 것만 잡는다 —
  // 한 줄보다 긴 주소나 번호는 꺾일 수밖에 없고, 붙임표와 빗금 뒤는 원래 줄이 바뀌는 자리다
  function isBrokenWord(node, word, width) {
    const read = readWord(node, word);
    const isKorean = /\p{Script=Hangul}/u.test(word[0]);

    return read.breaks.some((before) => isKorean || (read.width <= width && !/[-–/]/.test(before)));
  }

  function findBrokenWords(root) {
    const found = [];

    walk(root, (element) => {
      const nodes = ownTextNodes(element);
      const width = nodes.length ? lineWidth(element) : 0;
      const broken = nodes.flatMap((node) => [...node.textContent.matchAll(/\S+/g)].filter((word) => isBrokenWord(node, word, width)).map((word) => word[0]));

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
      .filter(isFocused)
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

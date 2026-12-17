# Figma MCP 로 시안 받기

시안 링크를 받았을 때 Figma 를 브라우저 (aside · Dev Mode · 복사) 로 열지 않고 Figma MCP 로 받는다. 받은 스냅샷 폴더는 `figma-read` 와 `check-result` 에 그대로 넘긴다 — 브라우저 복사본과 같은 방법으로 이어진다. Figma MCP 를 못 쓰면 (토큰 없음 · 만료 · 연결되지 않은 세션) `reading.md` 「브라우저 복사본」 을 쓴다.

Figma MCP 도구를 직접 부르지 않고 `scripts/figma-snapshot` 으로 받는다 — 호출 한도 · 기록 · 같은 형식 때문이다. `figma-snapshot` 이 오류를 내면 메시지대로 한다 (`/mcp` 로 figma 를 다시 연결 등). 인증은 Claude Code 에 연결된 Figma MCP OAuth 토큰을 스스로 읽는다 (환경 변수 `FIGMA_MCP_TOKEN` · `FIGMA_MCP_CREDENTIALS_FILE` 도). 토큰은 출력하지 않는다.

## 순서

1. **링크 확인** — `figma-snapshot link <Figma 주소>` 가 `<fileKey>\t<nodeId>` 한 줄을 낸다 (예: `figma.com/design/<파일키>/<이름>?node-id=12-34` → 노드 번호 `12:34`). branch 링크는 branchKey 를 fileKey 로, `/make/` 링크는 nodeId `0:1` 을 쓴다. 링크에는 섹션 · 프레임 · 카드 노드가 있어야 한다 — 노드가 없으면 노드가 있는 링크를 묻는다.
2. **스냅샷 받기** — `figma-snapshot fetch <링크> --out <스냅샷 폴더> --nodes <프레임 · 카드 노드들>`. 큰 섹션은 한 번에 다 받지 않고 카드 · 프레임마다 `--nodes` 로 나눠 받는다. 섹션 하나가 작으면 통째로 받는다. 스냅샷은 회사 자료라 git 이 추적하지 않는 자리 (보통 `attachments/`) 에 날짜와 노드를 붙여 둔다.
3. **색인과 시안 줄** — `figma-read <스냅샷 폴더> --list` 로 프레임 색인을, `figma-read <스냅샷 폴더> <노드>` 로 시안 줄을 낸다. 여러 프레임을 한꺼번에 내는 법은 `reading.md` 「시안 줄 한꺼번에 내기」 와 같다.
4. **빈 기준 값 채우기** — 시안 줄의 자리 · 크기 기준 값이 빈 자리 (`못 풂`) 는 `figma-snapshot expand <스냅샷 폴더> <노드>` 로 그 노드 하나만 펼쳐 (`expanded/<노드>.xml`, MCP 호출 1회) 다시 낸다. 펼치지 않고 스크린샷 (`shots/<노드>.png` — 필요하면 `figma-snapshot fetch … --shots <노드>`) 으로 보고 근거에 적어도 된다.
5. **빠진 시안 검사** — `check-result --copy <스냅샷 폴더>` 로 색인에서 빠진 시안이 있는지 본다.

## 스냅샷 폴더

`fetch` 가 만든 폴더에 들어 있는 것:

| 파일 | 무엇 |
|---|---|
| `manifest.json` | 받은 링크 · fileKey · 받은 노드 · 받은 때 (`fetchedAt`) · 파일 목록 |
| `metadata.xml` | 구조 — 노드 id · 이름 · x · y · width · height · 종류, 숨은 노드는 `hidden` |
| `context/<노드>.code.tsx` | React/Tailwind 꼴 디자인 컨텍스트 — 문구 · 색 · 글꼴 · 크기 · 여백 · 간격 · 모서리 · 그림자 · 선 · 주석 (`data-annotations`) |
| `context/<노드>.notes.txt` | 스타일 정의 · 컴포넌트 설명 |
| `vars/<노드>.json` | 변수 값 (`--no-vars` 면 없음) |
| `shots/<노드>.png` | 스크린샷 — 디자인 컨텍스트에 실려 온 그림을 저장한다. `--shots <노드>` 면 `get_screenshot` 으로 더 크게 다시 받는다 |
| `assets/` | 아이콘 SVG 등 자산 |
| `expanded/<노드>.xml` | `expand` 로 펼친 metadata |

`fetch` 는 쓴 Figma MCP 호출 수를 출력한다. 쓰기 전에 metadata 의 크기 · 자리와 디자인 컨텍스트의 색 · 글꼴이 몇 곳에서 맞는지 본다.

## 시안이 바뀌었는지

SKILL.md 5절 6번의 때에 본다.

- `figma-snapshot check <스냅샷 폴더>` — manifest 의 링크 · 노드로 다시 받아 (`--out <새 폴더>`, 안 주면 옆에 `<이름>-check-<날짜시각>` 폴더) 지난 스냅샷과 견주고 바뀐 것을 낸다. 첫 줄은 새 스냅샷 경로다. 종료 코드 0 같음 · 1 바뀜.
- 또는 `figma-snapshot fetch <링크> --out <새 스냅샷 폴더> --nodes …` 로 새 폴더에 받고 `figma-snapshot diff <지난 폴더> <새 폴더>`.
- `diff` 는 구조 → 디자인 컨텍스트 (클래스 · 글 · 이름 · 주석) → 변수 → 스크린샷 순서로 바뀐 것을 한국어 줄로 낸다. 바뀐 것이 없으면 「바뀐 것 없음」, 있으면 「바뀐 것 N개」 로 끝나고 종료 코드 1 이다.
- 바뀐 프레임은 `figma-read <새 스냅샷 폴더> --since <지난 스냅샷 폴더>` 로 뽑는다 — 종전 `figma-read <새 복사본> --since <지난 복사본>` 과 같다.

## 한계

- **인스턴스 안쪽 노드**: Figma MCP 는 인스턴스 (부품) 안쪽 노드를 접어서 준다 (metadata 에 그 안쪽 노드의 좌표 · 크기가 없다). 디자인 컨텍스트 코드에는 그 노드들도 들어 있지만 자리 좌표가 없다 → `figma-read` 결과에서 그 노드의 자리 · 크기 기준 값은 빈칸이고 근거에 `못 풂` 이 붙는다. `figma-snapshot expand <스냅샷 폴더> <노드>` 로 그 노드 하나만 펼치면 (MCP 호출 1회) 채워지거나, 스크린샷으로 보고 근거에 적는다. 전부 펼치면 카드 하나에 호출이 수십 번 든다 — 필요할 때만.
- **아이콘 이름**: Figma MCP 자료에 없어 그 기준 값은 빈칸이고 근거에 `못 풂` 이 붙는다 — 스크린샷으로 보고 적거나 그대로 「물음」 으로 둔다.
- **호출 한도**: Figma MCP 의 읽기 도구는 좌석마다 하루 한도가 있다 (Dev 좌석 200회 — `whoami` 로 확인). 스냅샷 하나에 create_session 1 + get_metadata 1 + 노드마다 get_design_context · get_variable_defs 2회 (+ `--shots` · `--assets` 면 더). 한도를 아끼는 법: 화면 전체를 한 번 받아 두고 같은 스냅샷을 다시 쓴다; 다시 받기는 정해진 때만 (`figma-snapshot check`); `expand` 는 꼭 필요한 노드만. `--no-vars` 는 변수 풀이가 필요 없을 때만.
- **자료 보관**: 스냅샷은 회사 시안이라 git 이 추적하지 않는 자리 (보통 `attachments/`) 에 날짜 · 노드와 함께 둔다. 스크린샷 · 자산 주소는 곧 만료되고 비밀처럼 다뤄 파일 · 기록에 옮겨 적지 않는다.
- **MCP 를 못 쓸 때** (토큰 없음 · 만료 · Figma MCP 가 연결되지 않은 세션): 지금의 브라우저 복사본 경로 (`reading.md` 「브라우저 복사본」) 를 쓴다. 두 입력은 같은 `figma-read` · `check-result` 로 이어진다.

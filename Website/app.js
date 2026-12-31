const $ = selector => document.querySelector(selector);
const offline = Boolean(window.pasteRelease);
const published = $('#checksum').dataset;
let release = window.pasteRelease || (published.version && {
  version: published.version, bytes: Number(published.bytes), sha256: $('#checksum code').textContent
});
let english = false;
let tab = 'all';
let selected;
const t = (zh, en) => english ? en : zh;
const icon = name => `<svg aria-hidden="true"><use href="#${name}"/></svg>`;

// All demo data is static. Only an explicit copy action writes to the clipboard.
const examples = [
  { kind:'note', title:['文本','Text'], color:'#f7a42b', mark:'', age:1, star:true,
    value:['周五设计评审\n\n· 首页视觉方案\n· 深色模式适配\n· 新版本发布计划','Friday design review\n\n· Homepage visuals\n· Dark mode\n· Release plans'] },
  { kind:'photo', title:['图片','Image'], color:'#e86173', mark:'', age:3, value:['山间日落','Mountain sunset'] },
  { kind:'cmd', title:['命令','Command'], color:'#444752', mark:'>_', age:5, star:true,
    value:'git status\ngit log --oneline\ngit diff --stat' },
  { kind:'link', title:['链接','Link'], color:'#258af3', mark:'', age:8, value:'https://developer.apple.com/' },
  { kind:'color', title:['色值','Color'], color:'#8457e8', mark:'', age:12, star:true, value:'#6658EA' },
  { kind:'cmd', title:['命令','Command'], color:'#444752', mark:'>_', age:16, value:'go build -o app ./cmd/server' },
  { kind:'cmd', title:['命令','Command'], color:'#444752', mark:'>_', age:22, value:'cargo build --release' },
  { kind:'cmd', title:['命令','Command'], color:'#444752', mark:'>_', age:25, value:'docker compose up -d' }
];
const value = item => Array.isArray(item.value) ? t(...item.value) : item.value;
function content(item) {
  switch (item.kind) {
    case 'photo': return `<img src="assets/lake.svg" alt="${value(item)}">`;
    case 'link': return `<span class="logo">${icon('apple')}</span><strong>Apple Developer</strong><small>developer.apple.com</small>`;
    case 'cmd': return item.value.replace(/^(\w+) (\w+)/gm,'<b>$1</b> <i>$2</i>').replace(/(-+[a-z]+)/g,'<u>$1</u>');
    default: return value(item);
  }
}
function renderCards() {
  const cards = $('.cards');
  const query = $('#query').value.trim().toLowerCase();
  cards.replaceChildren();
  document.querySelectorAll('[data-tab]').forEach(button => {
    button.setAttribute('aria-pressed', button.dataset.tab === tab);
  });
  for (const item of examples) {
    if (tab === 'cmd' && item.kind !== 'cmd' || tab === 'fav' && !item.star) continue;
    if (![...item.title, value(item)].join(' ').toLowerCase().includes(query)) continue;
    const card = document.createElement('button');
    card.className = 'card ' + item.kind;
    card.style.setProperty('--color', item.color);
    card.innerHTML = `<span class="cap"><span>${t(...item.title)}<small>${item.age}${t(' 分钟前',' min ago')}</small></span>
      <span aria-hidden="true" class="badge">${item.mark}</span></span>
      <span class="content">${content(item)}</span>`;
    card.tabIndex = cards.childElementCount ? -1 : 0;
    card.onfocus = () => selectCard(card);
    card.onclick = () => {
      selectCard(card);
      selected = item;
      $('dialog h3').textContent = t(...item.title);
      if (item.kind === 'photo') $('.detail').innerHTML = content(item);
      else $('.detail').textContent = value(item);
      $('#copyButton').hidden = item.kind === 'photo';
      $('#copyButton span').textContent = t('复制示例','Copy sample');
      $('dialog').showModal();
    };
    cards.append(card);
  }
  if (!cards.childElementCount) {
    const empty = document.createElement('p');
    empty.className = 'empty';
    empty.textContent = t('没有匹配的示例，试试 git', 'No samples found. Try git.');
    cards.append(empty);
  }
  cards.scrollTo({left:0, behavior:'instant'});
  updatePaging();
}

const strip = $('.cards');
function selectCard(card) {
  for (const element of strip.querySelectorAll('.card')) {
    element.tabIndex = element === card ? 0 : -1;
  }
}

function updatePaging() {
  $('#prev').disabled = strip.scrollLeft <= 1;
  $('#next').disabled = strip.scrollLeft + strip.clientWidth >= strip.scrollWidth - 1;
}

function pageCards(direction) {
  const card = strip.querySelector('.card');
  if (!card) return;
  const step = card.offsetWidth + parseFloat(getComputedStyle(strip).columnGap);
  strip.scrollBy({left: direction * step});
}

$('#prev').onclick = () => pageCards(-1);
$('#next').onclick = () => pageCards(1);
strip.addEventListener('scroll', updatePaging, {passive: true});
new ResizeObserver(updatePaging).observe(strip);
$('#demo').onkeydown = event => {
  if (event.target === $('#query') || event.altKey || event.metaKey || event.ctrlKey) return;
  const current = strip.querySelector('[tabindex="0"]');
  if (!current) return;
  const target = {
    ArrowLeft: current.previousElementSibling || current,
    ArrowRight: current.nextElementSibling || current,
    Home: strip.firstElementChild,
    End: strip.lastElementChild
  }[event.key];
  if (!(target instanceof HTMLElement)) return;
  event.preventDefault();
  target.focus({preventScroll:true});
  target.scrollIntoView({block:'nearest', inline:'nearest'});
};

function toggleMenu(open) {
  $('#menuButton').setAttribute('aria-expanded', open);
  $('#menuButton').innerHTML = icon(open ? 'close' : 'menu');
  $('#navigation').classList.toggle('open', open);
}
$('#menuButton').onclick = () => {
  const open = !$('#navigation').classList.contains('open');
  toggleMenu(open);
  if (open) $('#navigation a').focus({preventScroll:true});
};
document.addEventListener('click', event => {
  if ($('#navigation').classList.contains('open') && !event.composedPath().includes($('#menuButton'))) toggleMenu(false);
});
$('header').addEventListener('focusout', event => {
  if (event.relatedTarget && !$('header').contains(event.relatedTarget)) toggleMenu(false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && $('#navigation').classList.contains('open')) {
    toggleMenu(false);
    $('#menuButton').focus();
  }
});
$('dialog').onclick = event => {
  if (event.target === $('dialog')) {
    const {left,right,top,bottom} = event.target.getBoundingClientRect();
    if (event.clientX < left || event.clientX > right || event.clientY < top || event.clientY > bottom) event.target.close();
  }
};

// The local ZIP only includes the original wallpaper and sample illustration.
const captions = {
  'panel-search':['搜索面板 · 按来源、日期或类型缩小范围。','Search · Narrow results by app, date or type.'],
  'panel-commands':['命令分类板 · 高亮显示参数，保留原始命令。','Commands · Check highlighted arguments and keep the original text.'],
  'preview-color':['色值预览 · 复制为 HEX、RGB 或 HSL。','Color preview · Copy HEX, RGB or HSL values.'],
  'preview-json':['JSON 预览 · 展开紧凑的 JSON，原文保持不变。','JSON preview · Expand compact JSON without changing the original.']
};
function showShot(button) {
  for (const option of document.querySelectorAll('[data-shot]')) {
    option.setAttribute('aria-pressed', option === button);
  }
  const key = button.dataset.shot;
  const image = $('#native');
  $('.stage').scrollLeft = 0;
  image.alt = t(...captions[key]);
  $('figcaption').textContent = image.alt;
  image.src = 'assets/' + key + '.png';
  image.classList.toggle('preview', key.startsWith('preview'));
}
$('.shots').hidden = offline;
document.body.classList.toggle('offline', offline);
for (const button of document.querySelectorAll('[data-shot]')) {
  button.onclick = () => showShot(button);
}

document.querySelectorAll('[data-en]').forEach(el => el.dataset.zh = el.textContent);
function render() {
  document.documentElement.lang = t('zh-Hans','en');
  document.title = t('Paste — Mac 剪贴板管理工具','Paste — Clipboard manager for Mac');
  document.querySelectorAll('[data-en]').forEach(el => el.textContent = t(el.dataset.zh, el.dataset.en));
  $('#lang').textContent = t('EN','中文');
  $('#lang').ariaLabel = t('Switch to English','切换到中文');
  $('#theme').ariaLabel = t('切换外观','Toggle theme');
  $('#query').placeholder = t('搜索示例','Search samples');
  $('#query').ariaLabel = $('#query').placeholder;
  $('#searchButton').ariaLabel = $('#query').placeholder;
  $('dialog form button').ariaLabel = t('关闭','Close');
  $('#menuButton').ariaLabel = t('菜单','Menu');
  $('#demo').ariaLabel = t('剪贴板演示','Clipboard demo');
  $('#prev').ariaLabel = t('上一项','Previous item');
  $('#next').ariaLabel = t('下一项','Next item');
  if (!offline) showShot($('[data-shot][aria-pressed=true]'));
  renderVersion();
  renderCards();
}
$('#lang').onclick = () => { english = !english; render(); };
function setTheme(dark) {
  document.body.classList.toggle('dark', dark);
  $('#theme').innerHTML = icon(dark ? 'sun' : 'moon');
}
$('#theme').onclick = () => setTheme(!document.body.classList.contains('dark'));
$('#tabs').onclick = event => {
  const button = event.target.closest('[data-tab]');
  if (!button) return;
  tab = button.dataset.tab;
  $('#query').value = '';
  renderCards();
};
$('#searchButton').onclick = () => {
  const input = $('#query');
  input.hidden = !input.hidden;
  input.value = '';
  $('#searchButton').setAttribute('aria-expanded', !input.hidden);
  if (!input.hidden) input.focus();
  else $('#searchButton').focus();
  renderCards();
};
$('#query').oninput = renderCards;
$('#query').onkeydown = event => {
  if (event.key === 'Escape') $('#searchButton').click();
};
$('#copyButton').onclick = async () => {
  try {
    await navigator.clipboard.writeText(value(selected));
    $('#copyButton span').textContent = t('已复制','Copied');
  } catch {
    $('#copyButton span').textContent = t('请选择上方内容手动复制','Select the text above to copy');
  }
};
setTheme(false);
render();

// Match all links to the displayed digest even when GitHub metadata is unavailable.
function renderVersion() {
  const platform = 'macOS 14.0+  ·  Apple Silicon & Intel';
  for (const el of document.querySelectorAll('.meta')) {
    el.textContent = release
      ? `v${release.version}  ·  ${platform}  ·  ${(release.bytes / 1e6).toFixed(1)} MB`
      : `${t('最新正式版', 'Latest release')}  ·  ${platform}`;
  }
  if (!offline && release) {
    const releases = 'https://github.com/patrickstar-developer/Paste/releases';
    for (const link of document.querySelectorAll('a.get')) {
      link.href = releases + '/download/v' + release.version + '/Paste-macOS.zip';
    }
    const notes = $('#releaseNotes');
    if (notes) notes.href = releases + '/tag/v' + release.version;
  }
  $('#checksum').hidden = !release?.sha256;
  if (release?.sha256) $('#checksum code').textContent = release.sha256;
}

async function loadRelease() {
  const response = await fetch('https://api.github.com/repos/patrickstar-developer/Paste/releases/latest');
  if (!response.ok) return;
  const latest = await response.json();
  const asset = latest.assets.find(item => item.name === 'Paste-macOS.zip');
  if (!asset || !/^v\d+\.\d+\.\d+$/.test(latest.tag_name)) return;
  const version = latest.tag_name.slice(1);
  if (release && version.localeCompare(release.version, 'en', {numeric: true}) <= 0) return;
  release = {
    version, bytes: asset.size,
    sha256: asset.digest?.match(/^sha256:([a-f0-9]{64})$/i)?.[1]
  };
  renderVersion();
}
if (!offline) loadRelease().catch(() => { /* Keep the static download links. */ });

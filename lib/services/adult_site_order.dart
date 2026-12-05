/// 成人站登记顺序与站 id 归一化（纯数据与纯函数，可单测）。
///
/// 本文件是 2026-12-05「修仙体系整套摘除」时从原修仙体系文件
/// 剥离出来的**非门禁部分**：原文件里的境界/修为/分档解锁整套已删，
/// 本表不再参与任何可见性判定——所有站一律直通显示。留下的只有
/// 两件与门禁无关的用途：
///
/// 1. [adultVideoSiteOrder]：成人站的登记顺序名单。影视区成人站
///    排版分组（在不在表里 = 是不是登记在册的成人站）与短剧成人
///    混入池的成人判定都读它；它只决定分组与归类，不决定可见性。
/// 2. [adultSiteIdForUnifiedId] / [adultJarKeyToCoreId]：统一表行 id
///    （种子 `seed_<id>`、jar `jar:<jarId>:<key>`、核心裸 id）归一化
///    成核心站 id。站源管理开关、全局搜索去重、短剧区 jar 站对位
///    都共用这一份归一化，口径不许分叉。
///
/// 表的构成沿革（摘除前的分档表，顺序原样保留、不洗牌）：删核心
/// 之前的核心登记顺序 201 条为底，2026-11-22 追加魔蚁合并新站
/// 72 条、2026-11-26 删 MissAV 重复登记 3 站、2026-11-28 按站点库
/// 成人标记补齐，现表内实数 375 条（明细沿革见 git 历史里原
/// 修仙体系文件该表注释）。增减站时同步改这里：新站追加到
/// 末尾、删站删掉对应行。
const adultVideoSiteOrder = <String>[
  'mjv011', 'huangguo', 'huangguotv', 'hgtvim', 'huai', 'hl365', 'sex8', 'hgdjv',
  'km2', 'cucumber', 'haijiao', 'md', 'utube', 'av91', 'lxs', 'javrate',
  'xszav', 'txfans', 'juyin', '99jj', 'dayday', 'dsav', 'kuaihuo', 'jack20',
  'gqck', 'wuyetv', 'hjw', 'pigav', 'sihucdn', 'sihu', 'xx9',
  '69vj', 'avcnn', 'javhd', 'fq', 'wnzs', 'tudou', 'xjh5', 'xj2',
  'missav', 'hddj', 'jm', 'getav', 'hsck', '123av',
  'dsd', 'lissav', 'xhamster', 'rou', 'pb', 'rouav', 'av18av', 'dage',
  'sporn', 'okxxx', '591av', 'avjoy', 'hanime', 'xvideo', 'ptt01', 'cporn',
  'xanimu', 'xx01', 'netflav', 'goodav', 'av6k', 'jav', 'jav777', 'airav',
  'go2av', 'mmtv7', 'zggjav', 'avbigplat', 'xhy11', 'pj5ti', 'thdh', 'hjapp',
  '17rip', 'javplay', 'javguru', 'wukong', 'chengren91', 'badyi', 'aiye',
  'av18avmcg', 'avtoday', 'hohoj', 'jptt', 'xojav', 'px8x', 'tinyav', 'pachub',
  'ssis', 'aisxpc', '321av', 'porncgw', 'xlook', 'hgdj', 'javmap', 'madao',
  'chinax', 'swagr', 'tanhua91', 'theporny', 'aimove', 'henhenlu', 'pandatv', 'mianfeiai',
  'avyanjiuyuan', 'xingkongfuli', 'ai2026', 'dj91', 'toptv', 'jin18', 'klxq', 'taose',
  'hongyan', 'naihenda', 'haijiao4k', 'uudj', 'madou', 'dj69', 'ywmm', 'luoliai',
  'shaofu', 'hgai', 'danai', 'yunmeng', 'javzw', 'hduanju', 'rscg91', 'aidj',
  'mose365', 'yiren', 'zwdj', 'hongxing', 'shunvwang', 'heitaoduanju', 'dingjiaseku', 'aiduanju',
  'fuchou', 'shunvqu', 'huangguazy', 'zwwm', 'hgaidj', 'jiuse', 'xianxia', 'ai4k',
  'muzi', 'guzhuang', 'nvdi', 'caoliu', 'djwo', 'hgkpz', 'huangduanju', 'jiuseduanju',
  'xj', 'hbook', 'hgdj58', 'jav188', 'duanjuone', 'crdj', 'javher', 'javwine',
  'lissavcn', 'pornhub', 'hongluo', 'ddys', 'javgg', 'javtiful', 'jable', 'vjav',
  'tiktvod', 'topjav', 'avhwa', 'javdino', 'javhdtube', 'javmit', 'roshy', 'abjav',
  'herexxx', 'japanwhores', 'javfun', 'koreanporn', 'mythav', 'senzuri', 'tokyomotion', 'x51',
  'taiav', 'rouvideo', 'porna91', 'asextv', 'kissjav', 'javtsunami', 'javsiri', 'sexkbj',
  'chinaxjx', 'wohs',
  'aijav', 'aosikazy', 'avdb', 'baofengzy', 'changzhangzy', 'chaoliu', 'ckzy', 'dadizy',
  'danaizizy', 'doudouzy', 'dyttzy', 'fanhaozy', 'feifanzy', 'ficeforand', 'guangsuzy', 'hanjuds',
  'haohuazy', 'heiheizy', 'heiliaozy', 'hmav', 'honglouzy', 'hongniuzy', 'hsckzy', 'huosuzy',
  'huyazy', 'ikunzy', 'insav', 'iqiyizy', 'javmenu', 'jipinzy', 'jisuzy', 'jjzy',
  'jkunzy', 'jp98zy', 'juliangzy', 'kuaichezy', 'laosepzy', 'lebozy', 'mangguozy', 'maoyanzy',
  'memojav', 'mmsq', 'moduzy', 'mtav', 'naixxzy', 'niuniuzy', 'nvku', 'okzy',
  'qinav', 'qipaosp', 'souavzy', 'sp91', 'subozy', 'suonizy', 'tanhuavip14', 'taohuazy',
  'tasexy', 'tianyazy', 'wsyzy', 'wujinzy', 'xhongyan', 'xiguazy', 'xingbazy', 'xingyezy',
  'yayazy', 'yinghuazy', 'yuanlibzy', 'yutuzy', 'zuidazy', 'zy360', 'hstv', 'eroshort', 'whos', 'youzidj', 'yzaikan', 'one', 'tgpianku',
  'youguo', 'manman', 'luguo', 'liuguo', 'liguo', 'ningguo',
  '91sanji', 'xandaskday', 'aiwu', '91crdjai', 'dabaitu_video', 'huangguomanju', 'aihi', 'aiyinhang',
  'aipornx', 'ywly', 'kankux', 'sexaix', 'heitao', 'hghub', 'jinguo', 'jinguo_jg',
  'legado_8008_0', 'legado_8010_0', 'legado_8114_0', 'legado_8140_0', 'lnkl', 'huangdou', 'javverse', 'v01',
  'hysxs', 'puapua', 'ns', 'coolinet', 'javpk', 'qmdj', 'hxc', 'uu',
  'hj1', 'jav380', 'avbebe', 'avple', 'njav', 'qysq', 'hgdjapp',
  'seku', 'kp14', '-yue2', 'ykf', 'kfz', 'cn', 'bnzb', 'supjav',
  'rohu', 'yporn', 'javdb', 'livetv', 'qishe', '52av', 'xiuguo', 'maiyoux',
  'user_m3u', 'm3u_zhubo', 'm3u_luanlun', 'm3u_huayu', 'm3u_guochan', 'm3u_xuesheng', 'm3u_tanhua', 'm3u_riben',
  'm3u_oumei', 'm3u_heilian', 'm3u_community10', 'm3u_community11', 'm3u_wuma', 'm3u_wanghong', 'm3u_xingba', 'm3u_chengtou',
  'm3u_zhifu', 'm3u_qunjiao', 'm3u_mingxing', 'm3u_zipai', 'm3u_avxiongdi', 'm3u_guochanse', 'm3u_riben2', '1000novel',
  '69story', 'buliang', 'canovel', 'cheniyo', 'cjg', 'h528', 'hwg4', 'jywx2',
  'lbwen', 'ssxxs', 'yinse', '55comics', 'csmanhua', 'ho5ho', 'modu18', 'hsvoice31',
];

/// 某站是不是登记在册的成人视频站（纯函数）：统一表行 id 先归一
/// 化成核心站 id，再查 [adultVideoSiteOrder] 名单。名单外的站
/// （从未进过核心的 jar/种子独占站、YouTube、直播站等）返回
/// false，按非成人站处理。
bool isRegisteredAdultVideoSite(String siteId) =>
    _adultVideoSiteOrderSet.contains(adultSiteIdForUnifiedId(siteId));

final _adultVideoSiteOrderSet = adultVideoSiteOrder.toSet();

/// jar 登记 key → 核心站 id 的别名（只列规则算不出来的）：
/// - 数字头站：jar key 是 Rust 模块名（如 `av123`），核心站 id 是
///   文件名（如 `123av`），mod.rs 里 `#[path]` 映射过来的；
/// - `zaketxfans`：jar 登记 key 本身少写了一个 a（应为 `zakatxfans`），
///   类名是 `ZakaTxfansAmns`，站是 `txfans`；
/// - `whos`：核心站 id 是旧拼写 `wohs`（whos.tv），jar 登记已用修正
///   拼写，另有一条 key 就是 `wohs` 的登记，两行同站同档。
const _adultJarKeyAliases = <String, String>{
  'av123': '123av',
  'av321': '321av',
  'av591': '591av',
  'jj99': '99jj',
  'rip17': '17rip',
  'vj69': '69vj',
  'zaketxfans': 'txfans',
  'whos': 'wohs',
};

/// 影视区统一表里的行 id → 核心站 id（分档用的裸 id）。
///
/// - 种子行 `seed_<id>`：seedId 本身就是核心站 id；
/// - jar 行 `jar:<jarId>:<key>`：key 去掉 `Zaka`/`zaka` 前缀后全小写，
///   再过一遍别名表；key 本身就是核心站 id 的（如 `haijiao4k`、
///   `hgdj58`、`rouvideo`、`wohs`、`xj2`、`dsav`）原样返回；
/// - 核心行等裸 id：原样返回。
/// 归一化后仍不在登记表里的（如从未进过核心的 jar/种子站、YouTube、
/// 直播站）查档位返回 null，按非成人站原样保留——删核心之前它们
/// 也没分过档，行为不变。
String adultSiteIdForUnifiedId(String unifiedId) {
  if (unifiedId.startsWith('seed_')) return unifiedId.substring(5);
  if (unifiedId.startsWith('jar:')) {
    final key = unifiedId.split(':').last;
    return adultJarKeyToCoreId(key);
  }
  return unifiedId;
}

/// jar 登记 key → 核心站 id（见 _adultJarKeyAliases）。短剧区加载代码
/// 复用同一份归一化：jar 内置站按 key 找到对应的裸站 id。
String adultJarKeyToCoreId(String key) {
  var stripped = key;
  if (stripped.toLowerCase().startsWith('zaka')) {
    stripped = stripped.substring(4);
  }
  final lowered = stripped.toLowerCase();
  return _adultJarKeyAliases[lowered] ?? lowered;
}


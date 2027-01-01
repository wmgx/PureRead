import Foundation

/// 静态 1-to-1 繁简码位映射与高速 UTF-16 归一化引擎：
/// - 覆盖全部 BMP 汉字区间（0x3400...0x9FFF, 0xF900...0xFAFF）共 2904 对 1-to-1 幂等繁简码位；
/// - 运行期零 ICU `StringTransform` 调用，栈缓冲 `ContiguousArray<UInt16>` 查表吞吐 > 150 MB/s；
/// - 严格保持 UTF-16 长度不变，兼供 `PureReadFTSTokenizer` 与 `ReadingHighlight.foldSimplifiedLengthPreserving` 复用。
public enum PureReadCJKFolder {
    private static let mainBase: Int = 0x3400
    private static let mainCount: Int = 0xA000 - 0x3400 // 27,648 entries (~55 KB)
    private static let compatBase: Int = 0xF900
    private static let compatCount: Int = 0xFB00 - 0xF900 // 512 entries (~1 KB)

    /// 紧凑静态繁简配对串（每 2 个 BMP 码位为一组：奇数位繁体 -> 偶数位简体）。
    private static let packedPairs: String = [
        "㑳㑇㘚㘎㠏㟆㥮㤘㩜㨫㩳㧐䃮鿎䊷䌶䋙䌺䋻䌾䝼䞍䥑鿏䬗扬䯀䯅䰾鲃䱽䲝䲁鳚䲘鳤䴉鹮䶧咬丟丢並并乾干亂乱亙亘亞亚佇伫佈布佔占併并來来侖仑侶侣侷局俁俣係系俔伣俠侠俬私俱具倀伥倆俩倈俫倉仓個个們们倖幸倣仿倫伦偉伟側侧偵侦偽伪傑杰傖伧傘伞備备傢家傭佣傯偬",
        "傳传傴伛債债傷伤傾倾僂偻僅仅僇戮僉佥僑侨僕仆僞伪僥侥僨偾僱雇價价儀仪儂侬億亿儈侩儉俭儐傧儔俦儕侪儘尽償偿優优儲储儷俪儸㑩儺傩儻傥儼俨兇凶兌兑兒儿兗兖內内兩两冊册冪幂凈净凍冻凜凛凱凯別别刪删剄刭則则剋克剎刹剗刬剛刚剝剥剮剐剴剀創创剷铲劃划劇剧",
        "劉刘劊刽劌刿劍剑劏㓥劑剂劚㔉勁劲動动勗勖務务勛勋勝胜勞劳勢势勩勚勱劢勳勋勵励勸劝勻匀匭匦匯汇匱匮區区協协卹恤卻却厙厍厠厕厭厌厲厉厴厣參参叄叁叢丛吒咤吢吣吳吴吶呐呂吕咷啕咼呙員员唄呗唚吣唸念問问啓启啞哑啟启啢唡喎㖞喚唤喨亮喪丧喫吃喬乔單单喲哟",
        "嗆呛嗇啬嗊唝嗎吗嗚呜嗩唢嗶哔嘆叹嘍喽嘔呕嘖啧嘗尝嘜唛嘩哗嘮唠嘯啸嘰叽嘵哓嘸呒嘽啴噓嘘噚㖊噝咝噠哒噥哝噦哕噯嗳噲哙噴喷噸吨噹当嚀咛嚇吓嚌哜嚐尝嚕噜嚙啮嚥咽嚦呖嚨咙嚮向嚲亸嚳喾嚴严嚶嘤囀啭囁嗫囂嚣囅冁囈呓囉啰囍禧囑嘱囓啮囪囱圇囵國国圍围園园圓圆",
        "圖图團团垵埯埡垭埰采執执堅坚堊垩堖垴堝埚堯尧報报場场塊块塋茔塏垲塒埘塗涂塚冢塢坞塤埙塵尘塹堑墊垫墜坠墮堕墳坟墶垯墻墙墾垦壇坛壋垱壎埙壓压壘垒壙圹壚垆壜坛壞坏壟垄壠垅壢坜壩坝壪塆壯壮壺壶壼壸壽寿夠够夢梦夥伙夾夹奐奂奧奥奩奁奪夺奬奖奮奋奼姹妝妆",
        "姊姐姍姗姦奸姪侄娛娱婁娄婦妇婭娅媧娲媯妫媼媪媽妈嫋袅嫗妪嫵妩嫻娴嫿婳嬀妫嬃媭嬈娆嬋婵嬌娇嬙嫱嬝袅嬡嫒嬤嬷嬪嫔嬰婴嬸婶孃娘孌娈孫孙學学孿孪宮宫寢寝實实寧宁審审寫写寬宽寵宠寶宝尅克將将專专尋寻對对導导尷尴屆届屍尸屓屃屜屉屢屡層层屨屦屬属岡冈峴岘",
        "島岛峽峡崍崃崑昆崗岗崙仑崢峥崬岽嵐岚嶁嵝嶄崭嶇岖嶔嵚嶗崂嶠峤嶢峣嶧峄嶨峃嶮崄嶴岙嶸嵘嶺岭嶼屿巋岿巒峦巔巅巖岩巰巯帥帅師师帳帐帶带幀帧幃帏幗帼幘帻幟帜幣币幫帮幬帱幹干幾几庫库廁厕廂厢廄厩廈厦廎庼廚厨廝厮廟庙廠厂廡庑廢废廣广廩廪廬庐廳厅廻回弒弑",
        "弔吊弳弪張张強强彆别彈弹彌弥彎弯彙汇彞彝彠彟彥彦彿佛後后徑径從从徠徕復复徬彷徵征徹彻恆恒恥耻悅悦悞悮悳德悵怅悶闷悽凄惡恶惱恼惲恽惻恻愛爱愜惬愨悫愴怆愷恺愾忾慄栗慇殷態态慍愠慘惨慚惭慟恸慣惯慤悫慪怄慫怂慮虑慳悭慶庆慼戚慾欲憂忧憊惫憐怜憑凭憒愦",
        "憖慭憚惮憤愤憫悯憮怃憲宪憶忆懃勤懇恳應应懌怿懍懔懞蒙懟怼懣懑懨恹懮忧懲惩懶懒懷怀懸悬懺忏懼惧懾慑戀恋戇戆戔戋戧戗戩戬戰战戱戯戲戏戶户拋抛挩捝挾挟捨舍捫扪捲卷掃扫掄抡掗挜掙挣掛挂採采揀拣揚扬換换揮挥搆构損损搖摇搗捣搥捶搧扇搨拓搵揾搶抢搾榨摀捂",
        "摑掴摜掼摟搂摯挚摳抠摶抟摺折摻掺撈捞撏挦撐撑撓挠撚捻撝㧑撟挢撢掸撣掸撥拨撫抚撲扑撳揿撻挞撾挝撿捡擁拥擄掳擇择擊击擋挡擓㧟擔担據据擠挤擣捣擬拟擯摈擰拧擱搁擲掷擴扩擷撷擺摆擻擞擼撸擾扰攄摅攆撵攏拢攔拦攖撄攙搀攛撺攜携攝摄攢攒攣挛攤摊攪搅攬揽敗败",
        "敘叙敵敌數数斂敛斃毙斆敩斕斓斬斩斷断於于昇升時时晉晋晝昼暈晕暉晖暘旸暢畅暫暂暱昵曄晔曆历曇昙曉晓曏向曖暧曠旷曨昽曬晒書书會会朧胧東东枒丫柵栅桿杆梔栀梘枧條条梟枭梲棁棄弃棖枨棗枣棟栋棡㭎棧栈棲栖棶梾椏桠楊杨楓枫楨桢業业極极榖谷榪杩榮荣榲榅榿桤",
        "構构槍枪槓杠槖橐槤梿槧椠槨椁槳桨樁桩樂乐樅枞樑梁樓楼標标樞枢樣样樸朴樹树樺桦橈桡橋桥機机橢椭橫横檁檩檉柽檔档檜桧檝楫檟槚檢检檣樯檮梼檯台檳槟檸柠檻槛櫃柜櫓橹櫚榈櫛栉櫝椟櫞橼櫟栎櫥橱櫧槠櫨栌櫪枥櫫橥櫬榇櫱蘖櫳栊櫸榉櫺棂櫻樱欄栏權权欏椤欒栾欖榄",
        "欞棂欵款欽钦歎叹歐欧歛敛歟欤歡欢歲岁歷历歸归歿殁殘残殞殒殤殇殨㱮殫殚殮殓殯殡殰㱩殲歼殺杀殼壳毀毁毆殴毬球毿毵氂牦氈毡氌氇氣气氫氢氬氩氳氲氹凼氾泛汎泛汙污決决沍冱沒没沖冲況况洩泄洶汹浹浃涇泾涼凉淒凄淚泪淥渌淨净淪沦淵渊淶涞淺浅渙涣減减渢沨渦涡",
        "測测渾浑湊凑湞浈湧涌湯汤溈沩準准溝沟溫温溮浉溳涢溼湿滄沧滅灭滌涤滎荥滬沪滯滞滲渗滷卤滸浒滻浐滾滚滿满漁渔漊溇漚沤漢汉漣涟漬渍漲涨漵溆漸渐漿浆潁颍潑泼潔洁潙沩潛潜潤润潯浔潰溃潷滗潿涠澀涩澆浇澇涝澐沄澗涧澠渑澤泽澦滪澩泶澮浍澱淀濁浊濃浓濕湿濘泞",
        "濚溁濜浕濟济濤涛濫滥濬浚濰潍濱滨濺溅濼泺濾滤瀂澛瀅滢瀆渎瀇㲿瀉泻瀋沈瀏浏瀕濒瀘泸瀝沥瀟潇瀠潆瀦潴瀧泷瀨濑瀰弥瀲潋瀾澜灃沣灄滠灑洒灕漓灘滩灝灏灠漤灣湾灤滦灧滟災灾為为烏乌烴烃無无煉炼煒炜煙烟煢茕煥焕煩烦煬炀煱㶽熅煴熒荧熗炝熱热熲颎熾炽燁烨燄焰",
        "燈灯燉炖燐磷燒烧燙烫燜焖營营燦灿燬毁燭烛燴烩燶㶶燻熏燼烬燾焘燿耀爍烁爐炉爛烂爭争爲为爺爷爾尔牀床牆墙牋笺牘牍牽牵犖荦犢犊犧牺狀状狹狭狽狈猙狰猶犹猻狲獁犸獃呆獄狱獅狮獎奖獨独獪狯獫猃獮狝獰狞獱㺍獲获獵猎獷犷獸兽獺獭獻献獼猕玀猡現现琺珐琿珲瑋玮",
        "瑒玚瑣琐瑤瑶瑩莹瑪玛瑯琅瑲玱璉琏璡琎璣玑璦瑷璫珰環环璵玙璽玺瓊琼瓏珑瓔璎瓚瓒甌瓯甕瓮產产産产畝亩畢毕畫画異异當当疇畴疊叠痀佝痙痉痠酸痾疴瘂痖瘋疯瘍疡瘓痪瘞瘗瘡疮瘧疟瘮瘆瘲疭瘺瘘瘻瘘療疗癆痨癇痫癉瘅癒愈癘疠癟瘪癡痴癢痒癤疖癥症癧疬癩癞癬癣癭瘿",
        "癮瘾癰痈癱瘫癲癫發发皁皂皚皑皰疱皸皲皺皱盃杯盜盗盞盏盡尽監监盤盘盧卢盪荡眞真眥眦眾众睏困睜睁睞睐睪睾瞇眯瞘眍瞜䁖瞞瞒瞭了瞶瞆瞼睑矓眬矚瞩矯矫砲炮硏研硜硁硤硖硨砗硯砚碩硕碭砀碸砜確确碼码磑硙磚砖磣碜磧碛磯矶磽硗磾䃅礄硚礆硷礎础礙碍礡礴礦矿礪砺",
        "礫砾礬矾礮炮礱砻祕秘祿禄禍祸禎祯禕祎禡祃禦御禪禅禮礼禰祢禱祷禿秃秈籼稅税稈秆稏䅉稜棱稟禀種种稱称穀谷穇䅟穌稣積积穎颖穠秾穡穑穢秽穩稳穫获穭稆窩窝窪洼窮穷窯窑窵窎窶窭窺窥竄窜竅窍竇窦竈灶竊窃竪竖競竞筆笔筍笋筧笕筴䇲箇个箋笺箎篪箏筝箝钳節节範范",
        "築筑篋箧篔筼篤笃篩筛篳筚簀箦簆筘簍篓簞箪簡简簣篑簫箫簷檐簹筜簽签簾帘籃篮籌筹籐藤籙箓籛篯籜箨籟籁籠笼籤签籩笾籪簖籬篱籮箩籲吁粧妆粵粤糝糁糞粪糧粮糰团糲粝糴籴糶粜糹纟糾纠紀纪紂纣約约紅红紆纡紇纥紈纨紉纫紋纹納纳紐纽紓纾純纯紕纰紖纼紗纱紘纮紙纸",
        "級级紛纷紜纭紝纴紡纺紬䌷紮扎細细紱绂紲绁紳绅紵纻紹绍紺绀紼绋紿绐絀绌終终絃弦組组絅䌹絆绊絎绗結结絕绝絛绦絝绔絞绞絡络絢绚給给絨绒絰绖統统絲丝絳绛絶绝絹绢綁绑綃绡綆绠綈绨綉绣綌绤綏绥綐䌼綑捆經经綜综綞缍綠绿綢绸綣绻綫线綬绶維维綯绹綰绾綱纲網网",
        "綳绷綴缀綵彩綸纶綹绺綺绮綻绽綽绰綾绫綿绵緄绲緇缁緊紧緋绯緑绿緒绪緓绬緔绱緗缃緘缄緙缂線线緝缉緞缎締缔緡缗緣缘緦缌編编緩缓緬缅緯纬緱缑緲缈練练緶缏緹缇緻致縈萦縉缙縊缢縋缒縐绉縑缣縕缊縗缞縛缚縝缜縞缟縟缛縣县縧绦縫缝縭缡縮缩縱纵縲缧縳䌸縴纤縵缦",
        "縶絷縷缕縹缥總总績绩繃绷繅缫繆缪繒缯織织繕缮繚缭繞绕繡绣繢缋繩绳繪绘繫系繭茧繮缰繯缳繰缲繳缴繸䍁繹绎繼继繽缤繾缱繿䍀纈缬纊纩續续纍累纏缠纓缨纔才纖纤纘缵纜缆缽钵罃䓨罈坛罌罂罎坛罣挂罰罚罵骂罷罢羅罗羆罴羈羁羋芈羣群羥羟羨羡義义羶膻習习翫玩翬翚",
        "翹翘翺翱翽翙耬耧耮耢聖圣聞闻聯联聰聪聲声聳耸聵聩聶聂職职聹聍聽听聾聋肅肃脅胁脈脉脛胫脣唇脫脱脹胀腎肾腖胨腡脶腦脑腫肿腳脚腸肠膃腽膕腘膚肤膞䏝膠胶膩腻膽胆膾脍膿脓臉脸臍脐臏膑臘腊臚胪臟脏臠脔臢臜臥卧臨临臺台與与興兴舉举舊旧舖铺艙舱艤舣艦舰艫舻",
        "艱艰艷艳芻刍苧苎茲兹荊荆荳豆莊庄莖茎莢荚莧苋菓果華华菸烟萇苌萊莱萬万萵莴葉叶葒荭著着葤荮葦苇葯药葷荤蒐搜蒓莼蒔莳蒞莅蒼苍蓀荪蓆席蓋盖蓮莲蓯苁蓽荜蔔卜蔞蒌蔣蒋蔥葱蔦茑蔭荫蔴麻蕁荨蕆蒇蕎荞蕒荬蕓芸蕕莸蕘荛蕢蒉蕩荡蕪芜蕭萧蕷蓣薀蕰薈荟薊蓟薌芗",
        "薑姜薔蔷薘荙薟莶薦荐薩萨薳䓕薴苎薺荠藉借藍蓝藎荩藝艺藥药藪薮藭䓖藴蕴藶苈藷薯藹蔼藺蔺蘀萚蘄蕲蘆芦蘇苏蘊蕴蘋苹蘚藓蘞蔹蘢茏蘭兰蘺蓠蘿萝虆蔂處处虛虚虜虏號号虧亏虯虬蛺蛱蛻蜕蜆蚬蝕蚀蝟猬蝦虾蝨虱蝸蜗螄蛳螞蚂螢萤螮䗖螻蝼螿螀蟄蛰蟈蝈蟎螨蟣虮蟬蝉蟯蛲",
        "蟲虫蟶蛏蟻蚁蠅蝇蠆虿蠍蝎蠐蛴蠑蝾蠔蚝蠟蜡蠣蛎蠧蠹蠨蟏蠱蛊蠶蚕蠻蛮衆众衊蔑術术衚胡衛卫衝冲袞衮袴绔裊袅裏里補补裝装裡里製制複复褌裈褘袆褲裤褳裢褸褛褻亵襇裥襏袯襖袄襝裣襠裆襤褴襪袜襬䙓襯衬襲袭襴襕覈核見见覎觃規规覓觅視视覘觇覡觋覥觍覦觎親亲覬觊",
        "覯觏覲觐覷觑覺觉覽览覿觌觀观觴觞觶觯觸触訁讠訂订訃讣計计訊讯訌讧討讨訐讦訒讱訓训訕讪訖讫託托記记訛讹訝讶訟讼訢䜣訣诀訥讷訩讻訪访設设許许訴诉訶诃診诊註注証证詁诂詆诋詎讵詐诈詒诒詔诏評评詖诐詗诇詘诎詛诅詞词詠咏詡诩詢询詣诣試试詩诗詫诧詬诟詭诡",
        "詮诠詰诘話话該该詳详詵诜詼诙詿诖誄诔誅诛誆诓誇夸誌志認认誑诳誒诶誕诞誘诱誚诮語语誠诚誡诫誣诬誤误誥诰誦诵誨诲說说説说誰谁課课誶谇誹诽誼谊誾訚調调諂谄諄谆談谈諉诿請请諍诤諏诹諑诼諒谅論论諗谂諛谀諜谍諝谞諞谝諡谥諢诨諤谔諦谛諧谐諫谏諭谕諮谘諱讳",
        "諳谙諶谌諷讽諸诸諺谚諼谖諾诺謀谋謁谒謂谓謄誊謅诌謊谎謎谜謐谧謔谑謖谡謗谤謙谦謚谥講讲謝谢謠谣謡谣謨谟謫谪謬谬謭谫謳讴謹谨謾谩譁哗譅䜧證证譎谲譏讥譖谮識识譙谯譚谭譜谱譟噪譫谵譯译議议譴谴護护譸诪譽誉譾谫讀读變变讋詟讌䜩讎雠讒谗讓让讕谰讖谶讚赞",
        "讜谠讞谳豈岂豎竖豐丰豔艳豬猪豶豮貍狸貓猫貙䝙貝贝貞贞貟贠負负財财貢贡貧贫貨货販贩貪贪貫贯責责貯贮貰贳貲赀貳贰貴贵貶贬買买貸贷貺贶費费貼贴貽贻貿贸賀贺賁贲賂赂賃赁賄贿賅赅資资賈贾賊贼賑赈賒赊賓宾賕赇賙赒賚赉賜赐賞赏賠赔賡赓賢贤賣卖賤贱賦赋賧赕",
        "質质賫赍賬账賭赌賰䞐賴赖賵赗賸剩賺赚賻赙購购賽赛賾赜贄贽贅赘贇赟贈赠贊赞贋赝贍赡贏赢贐赆贓赃贔赑贖赎贗赝贛赣贜赃赬赪趕赶趙赵趨趋趲趱跡迹跼局踐践踡蜷踰逾踴踊蹌跄蹕跸蹟迹蹣蹒蹤踪蹧糟蹺跷躂跶躉趸躊踌躋跻躍跃躑踯躒跞躓踬躕蹰躚跹躡蹑躥蹿躦躜",
        "躪躏軀躯車车軋轧軌轨軍军軑轪軒轩軔轫軛轭軟软軤轷軫轸軲轱軸轴軹轵軺轺軻轲軼轶軾轼較较輅辂輇辁輈辀載载輊轾輒辄輓挽輔辅輕轻輛辆輜辎輝辉輞辋輟辍輥辊輦辇輩辈輪轮輬辌輯辑輳辏輸输輻辐輾辗輿舆轀辒轂毂轄辖轅辕轆辘轉转轍辙轎轿轔辚轝舆轟轰轡辔轢轹轤轳",
        "辦办辭辞辮辫辯辩農农迴回逕迳這这連连週周進进遊游運运過过達达違违遙遥遜逊遞递遠远適适遯遁遲迟遷迁選选遺遗遼辽邁迈還还邇迩邊边邏逻邐逦郟郏郵邮鄆郓鄉乡鄒邹鄔邬鄖郧鄧邓鄭郑鄰邻鄲郸鄴邺鄶郐鄺邝酇酂酈郦醃腌醖酝醜丑醞酝醫医醬酱醱酦醼宴釀酿釁衅釃酾",
        "釅酽釋释釐厘釒钅釓钆釔钇釕钌釗钊釘钉釙钋針针釣钓釤钐釦扣釧钏釩钒釵钗釷钍釹钕釺钎鈀钯鈁钫鈃钘鈄钭鈈钚鈉钠鈍钝鈎钩鈐钤鈑钣鈒钑鈔钞鈕钮鈞钧鈣钙鈥钬鈦钛鈧钪鈮铌鈰铈鈳钶鈴铃鈷钴鈸钹鈹铍鈺钰鈽钸鈾铀鈿钿鉀钾鉅钜鉈铊鉉铉鉋铇鉍铋鉑铂鉕钷鉗钳鉚铆鉛铅",
        "鉞钺鉢钵鉤钩鉦钲鉨鿭鉬钼鉭钽鉶铏鉸铰鉺铒鉻铬鉿铪銀银銃铳銅铜銍铚銑铣銓铨銖铢銘铭銚铫銛铦銜衔銠铑銣铷銥铱銦铟銨铵銩铥銪铕銫铯銬铐銱铞銲焊銳锐銷销銹锈銻锑銼锉鋁铝鋃锒鋅锌鋇钡鋌铤鋏铗鋒锋鋙铻鋝锊鋟锓鋣铘鋤锄鋥锃鋦锔鋨锇鋩铓鋪铺鋭锐鋮铖鋯锆鋰锂",
        "鋱铽鋶锍鋸锯鋼钢錁锞錄录錆锖錇锫錈锩錏铔錐锥錒锕錕锟錘锤錙锱錚铮錛锛錟锬錠锭錡锜錢钱錦锦錨锚錩锠錫锡錮锢錯错録录錳锰錶表錸铼鍀锝鍁锨鍃锪鍆钔鍇锴鍈锳鍊炼鍋锅鍍镀鍔锷鍘铡鍚钖鍛锻鍠锽鍤锸鍥锲鍩锘鍬锹鍰锾鍵键鍶锶鍺锗鍾钟鎂镁鎄锿鎇镅鎊镑鎔镕鎖锁",
        "鎗枪鎘镉鎚锤鎛镈鎡镃鎢钨鎣蓥鎦镏鎧铠鎩铩鎪锼鎬镐鎮镇鎰镒鎲镋鎳镍鎵镓鎶鿔鎸镌鎿镎鏃镞鏇镟鏈链鏌镆鏍镙鏐镠鏑镝鏗铿鏘锵鏜镗鏝镘鏞镛鏟铲鏡镜鏢镖鏤镂鏨錾鏰镚鏵铧鏷镤鏹镪鏺䥽鏽锈鐃铙鐋铴鐐镣鐒铹鐓镦鐔镡鐘钟鐙镫鐝镢鐠镨鐦锎鐧锏鐨镄鐫镌鐮镰鐯䦃鐲镯",
        "鐳镭鐵铁鐶镮鐸铎鐺铛鐿镱鑄铸鑈鿭鑊镬鑌镔鑑鉴鑒鉴鑔镲鑕锧鑞镴鑠铄鑣镳鑥镥鑭镧鑰钥鑱镵鑲镶鑷镊鑹镩鑼锣鑽钻鑾銮鑿凿钁䦆長长門门閂闩閃闪閆闫閈闬閉闭開开閌闶閎闳閏闰閑闲閒闲間间閔闵閘闸閡阂関关閣阁閥阀閧哄閨闺閩闽閫阃閬阆閭闾閱阅閲阅閶阊閹阉閻阎",
        "閼阏閽阍閾阈閿阌闃阒闆板闇暗闈闱闊阔闋阕闌阑闍阇闐阗闒阘闓闿闔阖闕阙闖闯闘斗關关闞阚闠阓闡阐闢辟闤阛闥闼阨厄阪坂陘陉陝陕陞升陣阵陰阴陳陈陸陆陽阳隄堤隉陧隊队階阶隕陨際际隨随險险隱隐隴陇隸隶隻只雋隽雖虽雙双雛雏雜杂雞鸡離离難难雲云電电霑沾霢霡",
        "霧雾霽霁靂雳靄霭靆叇靈灵靉叆靚靓靜静靦腼靨靥靷纼鞀鼗鞏巩鞝绱鞽鞒韁缰韃鞑韉鞯韋韦韌韧韍韨韓韩韙韪韜韬韞韫韮韭韻韵響响頁页頂顶頃顷項项順顺頇顸須须頊顼頌颂頎颀頏颃預预頑顽頒颁頓顿頗颇領领頜颌頡颉頤颐頦颏頭头頮颒頰颊頲颋頴颕頷颔頸颈頹颓頻频頽颓",
        "顆颗題题額额顎颚顏颜顒颙顓颛顔颜願愿顙颡顛颠類类顢颟顥颢顧顾顫颤顬颥顯显顰颦顱颅顳颞顴颧風风颭飐颮飑颯飒颱台颳刮颶飓颸飔颺飏颻飖颼飕飀飗飄飘飆飙飈飚飛飞飠饣飢饥飣饤飥饦飩饨飪饪飫饫飭饬飯饭飲饮飴饴飼饲飽饱飾饰飿饳餃饺餄饸餅饼餉饷養养餌饵餎饹",
        "餏饻餑饽餒馁餓饿餕馂餖饾餘余餚肴餛馄餜馃餞饯餡馅館馆餬糊餱糇餳饧餵喂餶馉餷馇餺馎餼饩餽馈餾馏餿馊饁馌饃馍饅馒饈馐饉馑饊馓饋馈饌馔饑饥饒饶饗飨饜餍饞馋饢馕馬马馭驭馮冯馱驮馳驰馴驯馹驲駁驳駐驻駑驽駒驹駔驵駕驾駘骀駙驸駛驶駝驼駟驷駡骂駢骈駭骇駰骃",
        "駱骆駸骎駿骏騁骋騂骍騅骓騌骔騍骒騎骑騏骐騖骛騙骗騤骙騧䯄騫骞騭骘騮骝騰腾騶驺騷骚騸骟騾骡驀蓦驁骜驂骖驃骠驄骢驅驱驊骅驌骕驍骁驏骣驕骄驗验驚惊驛驿驟骤驢驴驤骧驥骥驦骦驪骊驫骉骯肮髏髅髒脏體体髕髌髖髋髮发鬀剃鬆松鬍胡鬚须鬢鬓鬥斗鬧闹鬨哄鬩阋鬭斗",
        "鬮阄鬱郁鬹鬶魎魉魘魇魚鱼魛鱽魢鱾魨鲀魯鲁魴鲂魷鱿魺鲄鮁鲅鮃鲆鮊鲌鮋鲉鮍鲏鮎鲇鮐鲐鮑鲍鮒鲋鮓鲊鮚鲒鮜鲘鮝鲞鮞鲕鮣䲟鮦鲖鮪鲔鮫鲛鮭鲑鮮鲜鮳鲓鮶鲪鮺鲝鯀鲧鯁鲠鯇鲩鯉鲤鯊鲨鯒鲬鯔鲻鯕鲯鯖鲭鯛鲷鯝鲴鯡鲱鯢鲵鯤鲲鯧鲳鯨鲸鯪鲮鯫鲰鯰鲶鯴鲺鯷鳀鯽鲫鯿鳊鰁鳈",
        "鰂鲗鰃鳂鰆䲠鰈鲽鰉鳇鰍鳅鰏鲾鰐鳄鰒鳆鰓鳃鰜鳒鰟鳑鰠鳋鰣鲥鰥鳏鰧䲢鰨鳎鰩鳐鰭鳍鰮鳁鰱鲢鰲鳌鰳鳓鰵鳘鰷鲦鰹鲣鰺鲹鰻鳗鰼鳛鰾鳔鱂鳉鱅鳙鱈鳕鱉鳖鱒鳟鱔鳝鱖鳜鱗鳞鱘鲟鱝鲼鱟鲎鱠鲙鱣鳣鱤鳡鱧鳢鱨鲿鱭鲚鱯鳠鱷鳄鱸鲈鱺鲡鳥鸟鳧凫鳩鸠鳬凫鳲鸤鳳凤鳴鸣鳶鸢鳾䴓",
        "鴆鸩鴇鸨鴉鸦鴒鸰鴕鸵鴛鸳鴝鸲鴞鸮鴟鸱鴣鸪鴦鸯鴨鸭鴯鸸鴰鸹鴴鸻鴷䴕鴻鸿鴿鸽鵁䴔鵂鸺鵃鸼鵐鹀鵑鹃鵒鹆鵓鹁鵜鹈鵝鹅鵠鹄鵡鹉鵪鹌鵬鹏鵮鹐鵯鹎鵲鹊鵷鹓鵾鹍鶄䴖鶇鸫鶉鹑鶊鹒鶓鹋鶖鹙鶘鹕鶚鹗鶡鹖鶥鹛鶩鹜鶪䴗鶬鸧鶯莺鶲鹟鶴鹤鶹鹠鶺鹡鶻鹘鶼鹣鷀鹚鷁鹢鷂鹞鷄鸡",
        "鷈䴘鷊鹝鷓鹧鷖鹥鷗鸥鷙鸷鷚鹨鷥鸶鷦鹪鷫鹔鷯鹩鷲鹫鷳鹇鷸鹬鷹鹰鷺鹭鷽鸴鷿䴙鸂㶉鸇鹯鸌鹱鸏鹲鸕鸬鸘鹴鸚鹦鸛鹳鸝鹂鸞鸾鹵卤鹹咸鹺鹾鹼碱鹽盐麗丽麤粗麥麦麩麸麯曲麴麹麵面麼么麽么黃黄黌黉點点黨党黲黪黴霉黶黡黷黩黽黾黿鼋鼇鳌鼈鳖鼉鼍鼕冬鼴鼹齊齐齋斋齎赍",
        "齏齑齒齿齔龀齕龁齗龂齙龅齜龇齟龃齠龆齡龄齣出齦龈齧啮齩咬齪龊齬龉齲龋齶腭齷龌龍龙龎厐龐庞龑䶮龔龚龕龛龜龟"
    ].joined()

    private struct LookupTables: Sendable {
        let main: ContiguousArray<UInt16>
        let compat: ContiguousArray<UInt16>
    }

    private static let tables: LookupTables = {
        var main = ContiguousArray<UInt16>(repeating: 0, count: mainCount)
        var compat = ContiguousArray<UInt16>(repeating: 0, count: compatCount)
        let units = Array(packedPairs.utf16)
        var idx = 0
        while idx + 1 < units.count {
            let src = Int(units[idx])
            let dst = units[idx + 1]
            if src >= mainBase && src < mainBase + mainCount {
                main[src - mainBase] = dst
            } else if src >= compatBase && src < compatBase + compatCount {
                compat[src - compatBase] = dst
            }
            idx += 2
        }
        // 防御性幂等化：折叠传递链至不动点并斩断环，保证全部 65,536 BMP 码位满足 foldUTF16(foldUTF16(u)) == foldUTF16(u)
        func lookupRaw(_ u: UInt16) -> UInt16 {
            let idx = Int(u)
            if idx >= mainBase && idx < mainBase + mainCount {
                return main[idx - mainBase]
            }
            if idx >= compatBase && idx < compatBase + compatCount {
                return compat[idx - compatBase]
            }
            return 0
        }
        func resolveFixedPoint(_ start: UInt16) -> UInt16 {
            var current = start
            var visited = Set<UInt16>()
            visited.insert(start)
            while true {
                let next = lookupRaw(current)
                if next == 0 || next == current {
                    return current == start ? 0 : current
                }
                if !visited.insert(next).inserted {
                    return 0
                }
                current = next
            }
        }
        var resolvedMain = ContiguousArray<UInt16>(repeating: 0, count: mainCount)
        for i in 0..<mainCount where main[i] != 0 {
            resolvedMain[i] = resolveFixedPoint(UInt16(mainBase + i))
        }
        var resolvedCompat = ContiguousArray<UInt16>(repeating: 0, count: compatCount)
        for i in 0..<compatCount where compat[i] != 0 {
            resolvedCompat[i] = resolveFixedPoint(UInt16(compatBase + i))
        }
        return LookupTables(main: resolvedMain, compat: resolvedCompat)
    }()

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// 单码位 O(1) 1-to-1 繁转简查表（非繁体原样返回）。
    @inline(__always)
    public static func foldUTF16(_ u: UInt16) -> UInt16 {
        if u >= 0x3400 && u <= 0x9FFF {
            let mapped = tables.main[Int(u) - mainBase]
            return mapped != 0 ? mapped : u
        }
        if u >= 0xF900 && u <= 0xFAFF {
            let mapped = tables.compat[Int(u) - compatBase]
            return mapped != 0 ? mapped : u
        }
        return u
    }

    /// 严格等长（UTF-16 码元数不变）的静态繁转简折叠，彻底替代逐字 ICU `StringTransform`。
    public static func foldSimplifiedLengthPreserving(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let utf16 = raw.utf16
        var out = ContiguousArray<UInt16>()
        out.reserveCapacity(utf16.count)
        var changed = false
        for u in utf16 {
            let mapped = foldUTF16(u)
            if mapped != u { changed = true }
            out.append(mapped)
        }
        guard changed else { return raw }
        return out.withUnsafeBufferPointer { buf in
            String(utf16CodeUnits: buf.baseAddress!, count: buf.count)
        }
    }

    /// 全角 ASCII 转半角 + ASCII 大写转小写 + 静态繁转简（单码元 O(1)）。
    @inline(__always)
    public static func normalizeCodeUnit(_ u: UInt16) -> UInt16 {
        // Fullwidth ASCII !..~ (0xFF01...0xFF5E) -> 0x0021...0x007E
        var c = u
        if c >= 0xFF01 && c <= 0xFF5E {
            c -= 0xFEE0
        } else if c == 0x3000 {
            return 0x0020
        }
        if c >= 0x0041 && c <= 0x005A {
            return c + 32
        }
        return foldUTF16(c)
    }

    @inline(__always)
    public static func isZeroWidth(_ u: UInt16) -> Bool {
        u == 0x200B || u == 0x2060 || u == 0xFEFF || u == 0x00AD
    }

    @inline(__always)
    public static func isCJKCodeUnit(_ u: UInt16) -> Bool {
        (u >= 0x4E00 && u <= 0x9FFF)
            || (u >= 0x3400 && u <= 0x4DBF)
            || (u >= 0xF900 && u <= 0xFAFF)
            || (u >= 0x3040 && u <= 0x30FF)
            || (u >= 0xAC00 && u <= 0xD7AF)
    }

    @inline(__always)
    public static func isASCIILetterOrDigit(_ u: UInt16) -> Bool {
        (u >= 0x0030 && u <= 0x0039) || (u >= 0x0061 && u <= 0x007A) || (u >= 0x0041 && u <= 0x005A)
    }

    @inline(__always)
    public static func isZeroWidthScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return v == 0x200B || v == 0x2060 || v == 0xFEFF || v == 0x00AD
    }

    /// 判断标量是否属于中日韩文字（涵盖 BMP 汉字、CJK 扩展平面 B+ `0x20000...0x323AF`、假名与韩文谚文）。
    @inline(__always)
    public static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x20000 && v <= 0x323AF)
            || (v >= 0x3040 && v <= 0x30FF)
            || (v >= 0xAC00 && v <= 0xD7AF)
    }

    /// 判断标量是否属于非 CJK 词项字母或数字（覆盖 ASCII、带重音拉丁、希腊文、西里尔文与十进制数字）。
    @inline(__always)
    public static func isWordLetterOrDigitScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if (v >= 0x0030 && v <= 0x0039)
            || (v >= 0x0061 && v <= 0x007A)
            || (v >= 0x0041 && v <= 0x005A) {
            return true
        }
        guard !isCJKScalar(scalar) else { return false }
        return scalar.properties.isAlphabetic || CharacterSet.decimalDigits.contains(scalar)
    }

    @inline(__always)
    private static func isExtendedLatinScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x00C0 && v <= 0x00D6)
            || (v >= 0x00D8 && v <= 0x00F6)
            || (v >= 0x00F8 && v <= 0x024F)
            || (v >= 0x1E00 && v <= 0x1EFF)
            || (v >= 0x2C60 && v <= 0x2C7F)
            || (v >= 0xA720 && v <= 0xA7FF)
            || (v >= 0xAB30 && v <= 0xAB6F)
    }

    /// 标量级检索归一化：
    /// - 剥离零宽字符；全角 ASCII/空格转半角；ASCII 小写化；
    /// - BMP 汉字走静态 1-to-1 繁简表，Extension B+（`0x20000...0x323AF`）/假名/谚文原样保留；
    /// - 拉丁字母及其重音变体（如 `Schrödinger` / `café`）统一折叠为小写无变音形式（`schrodinger` / `cafe`）；
    /// - 希腊文、西里尔文等非拉丁字母（如 `Σωκράτης` / `Достоевский`）按词段做 NFC + Unicode 小写化，不破坏 CJK。
    public static func foldSearchScalarString(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)

        var nonLatinAlphaRun = String.UnicodeScalarView()
        var prevWasLatin = false

        func flushNonLatinAlphaRun() {
            guard !nonLatinAlphaRun.isEmpty else { return }
            let folded = String(nonLatinAlphaRun)
                .precomposedStringWithCanonicalMapping
                .lowercased(with: posixLocale)
            out.append(contentsOf: folded.unicodeScalars)
            nonLatinAlphaRun.removeAll(keepingCapacity: true)
        }

        for scalar in text.unicodeScalars {
            if isZeroWidthScalar(scalar) { continue }
            var v = scalar.value

            if v >= 0xFF01 && v <= 0xFF5E {
                flushNonLatinAlphaRun()
                v -= 0xFEE0
                if v >= 0x0041 && v <= 0x005A { v += 32 }
                out.append(UnicodeScalar(UInt8(v)))
                prevWasLatin = (v >= 0x0061 && v <= 0x007A)
                continue
            }
            if v == 0x3000 {
                flushNonLatinAlphaRun()
                out.append(UnicodeScalar(UInt8(0x20)))
                prevWasLatin = false
                continue
            }
            if v < 0x0080 {
                flushNonLatinAlphaRun()
                if v >= 0x0041 && v <= 0x005A {
                    v += 32
                    out.append(UnicodeScalar(UInt8(v)))
                    prevWasLatin = true
                } else {
                    out.append(scalar)
                    prevWasLatin = (v >= 0x0061 && v <= 0x007A)
                }
                continue
            }
            if (v >= 0x3400 && v <= 0x9FFF) || (v >= 0xF900 && v <= 0xFAFF) {
                flushNonLatinAlphaRun()
                let foldedU16 = foldUTF16(UInt16(v))
                if let mapped = UnicodeScalar(UInt32(foldedU16)) {
                    out.append(mapped)
                }
                prevWasLatin = false
                continue
            }
            if isCJKScalar(scalar) {
                flushNonLatinAlphaRun()
                out.append(scalar)
                prevWasLatin = false
                continue
            }
            if prevWasLatin && (v >= 0x0300 && v <= 0x036F) {
                continue
            }
            if isExtendedLatinScalar(scalar) {
                flushNonLatinAlphaRun()
                let folded = String(scalar).folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: posixLocale
                )
                out.append(contentsOf: folded.unicodeScalars)
                prevWasLatin = true
                continue
            }
            if scalar.properties.isAlphabetic {
                nonLatinAlphaRun.append(scalar)
                prevWasLatin = false
                continue
            }
            if !nonLatinAlphaRun.isEmpty && scalar.properties.generalCategory == .nonspacingMark {
                nonLatinAlphaRun.append(scalar)
                continue
            }
            flushNonLatinAlphaRun()
            out.append(scalar)
            prevWasLatin = false
        }

        flushNonLatinAlphaRun()
        return String(out)
    }

    /// 高速检索归一化：去零宽字符、全角转半角、多语种小写与拉丁变音折叠、静态 1-to-1 繁转简并裁剪首尾空白。
    public static func normalizeForSearch(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        return foldSearchScalarString(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 紧凑归一化流（繁转简 + 小写 + 去除全部空白与标点符号），用于 L1 引文子串验真与 5 级 Anchor 定位。
    public static func compactNormalized(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let folded = normalizeForSearch(raw)
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(folded.unicodeScalars.count)
        let skipSet = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        for scalar in folded.unicodeScalars {
            if !skipSet.contains(scalar) {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }
}

// MARK: - Lightweight Code Block Detection & Syntax Highlighter

public enum PureReadCodeTokenKind: String, Hashable, Sendable {
    case keyword
    case type
    case string
    case comment
    case number
    case attribute
}

public struct PureReadCodeToken: Hashable, Sendable {
    public let kind: PureReadCodeTokenKind
    /// UTF-16 range relative to the code body string passed to `tokenize`.
    public let range: NSRange

    public init(kind: PureReadCodeTokenKind, range: NSRange) {
        self.kind = kind
        self.range = range
    }
}

public struct PureReadFencedCodeBlock: Hashable, Sendable {
    public let fullRange: NSRange
    public let openingFenceRange: NSRange
    public let bodyRange: NSRange
    public let closingFenceRange: NSRange
    public let language: String

    public init(
        fullRange: NSRange,
        openingFenceRange: NSRange,
        bodyRange: NSRange,
        closingFenceRange: NSRange,
        language: String
    ) {
        self.fullRange = fullRange
        self.openingFenceRange = openingFenceRange
        self.bodyRange = bodyRange
        self.closingFenceRange = closingFenceRange
        self.language = language
    }
}

/// 零依赖轻量代码块识别与语法高亮分词器（严格基于 UTF-16 偏移，单趟线性扫描，适用于 Swift / Python / JS / TS / Go / Rust / C / Java / SQL / Shell / JSON）。
public enum PureReadCodeHighlighter {
    private static let baseKeywords: Set<String> = [
        // Swift / C-family / Java / Kotlin / Dart
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "import",
        "return", "if", "else", "guard", "switch", "case", "default", "for", "while", "repeat",
        "in", "where", "async", "await", "throws", "throw", "try", "catch", "do", "defer",
        "init", "deinit", "self", "super", "true", "false", "nil", "null", "undefined",
        "public", "private", "fileprivate", "internal", "open", "protected", "static", "final",
        "override", "mutating", "weak", "unowned", "actor", "some", "any", "typealias",
        "associatedtype", "as", "is", "break", "continue", "fallthrough", "inout", "abstract",
        "virtual", "const", "extern", "typedef", "sizeof", "template", "typename", "namespace",
        "using", "new", "delete", "nullptr", "void", "boolean", "implements", "extends",
        "package", "interface", "instanceof", "synchronized",
        // Python
        "def", "from", "elif", "not", "and", "or", "with", "except", "finally", "raise",
        "pass", "lambda", "yield", "True", "False", "None", "global", "nonlocal", "assert", "del",
        // JS / TS
        "function", "export", "this", "typeof", "readonly", "keyof",
        // Go
        "type", "map", "chan", "go", "select", "range",
        // Rust
        "fn", "mut", "pub", "trait", "impl", "mod", "use", "crate", "match", "loop", "move",
        "ref", "unsafe",
        // Shell
        "then", "fi", "done", "esac", "local", "echo", "exit"
    ]

    private static let sqlKeywords: Set<String> = [
        "select", "from", "where", "insert", "into", "values", "update", "set", "delete",
        "create", "table", "index", "drop", "alter", "join", "left", "right", "inner", "outer",
        "on", "group", "by", "order", "having", "limit", "offset", "as", "and", "or", "not",
        "in", "is", "null", "distinct", "count", "sum", "avg", "min", "max", "case", "when",
        "then", "else", "end", "union", "all", "primary", "key", "foreign", "references",
        "asc", "desc", "like", "between", "exists", "begin", "commit", "rollback"
    ]

    private static let primitiveTypes: Set<String> = [
        "int", "long", "short", "char", "float", "double", "bool", "byte", "unsigned", "signed",
        "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize",
        "f32", "f64", "str", "string", "number", "object", "never", "unknown",
        "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "size_t"
    ]

    private static let hashCommentLanguages: Set<String> = [
        "py", "python", "sh", "bash", "zsh", "shell", "rb", "ruby", "yml", "yaml", "toml",
        "r", "perl", "pl", "dockerfile", "makefile", "make", "ini", "conf", "cfg"
    ]

    private static let dashCommentLanguages: Set<String> = [
        "sql", "sqlite", "postgres", "postgresql", "mysql", "lua", "haskell", "hs"
    ]

    /// 扫描文本中的围栏代码块（```` ```lang\n...\n``` ````），返回严格 UTF-16 坐标集合；未闭合围栏自动忽略。
    public static func findFencedCodeBlocks(in text: String) -> [PureReadFencedCodeBlock] {
        guard text.contains("```") else { return [] }
        let ns = text as NSString
        let totalLength = ns.length
        guard totalLength >= 6 else { return [] }

        var blocks: [PureReadFencedCodeBlock] = []
        var openStart: Int? = nil
        var openFenceRange = NSRange(location: 0, length: 0)
        var openBodyStart = 0
        var openLang = ""

        var cursor = 0
        while cursor <= totalLength {
            let lineStart = cursor
            var lineEnd = lineStart
            while lineEnd < totalLength {
                let u = ns.character(at: lineEnd)
                if u == 0x0A || u == 0x0D { break }
                lineEnd += 1
            }
            let lineRange = NSRange(location: lineStart, length: lineEnd - lineStart)
            var nextCursor = lineEnd
            if nextCursor < totalLength {
                if ns.character(at: nextCursor) == 0x0D, nextCursor + 1 < totalLength, ns.character(at: nextCursor + 1) == 0x0A {
                    nextCursor += 2
                } else {
                    nextCursor += 1
                }
            } else {
                nextCursor = totalLength + 1
            }

            if lineRange.length >= 3 {
                let lineText = ns.substring(with: lineRange)
                let trimmed = lineText.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{3000}"))
                if trimmed.hasPrefix("```") {
                    let afterFence = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    if let start = openStart {
                        if afterFence.isEmpty || afterFence.allSatisfy({ $0 == "`" }) {
                            let bodyEnd = max(openBodyStart, lineStart)
                            let bodyRange = NSRange(location: openBodyStart, length: bodyEnd - openBodyStart)
                            let fullRange = NSRange(location: start, length: NSMaxRange(lineRange) - start)
                            blocks.append(
                                PureReadFencedCodeBlock(
                                    fullRange: fullRange,
                                    openingFenceRange: openFenceRange,
                                    bodyRange: bodyRange,
                                    closingFenceRange: lineRange,
                                    language: openLang
                                )
                            )
                            openStart = nil
                        }
                    } else {
                        let langToken = afterFence.split(whereSeparator: { $0.isWhitespace || $0 == "{" }).first.map(String.init) ?? ""
                        openStart = lineStart
                        openFenceRange = lineRange
                        openBodyStart = min(totalLength, nextCursor)
                        openLang = langToken.lowercased()
                    }
                }
            }

            if nextCursor > totalLength { break }
            cursor = nextCursor
        }
        return blocks
    }

    /// 对代码正文执行单趟 UTF-16 词法着色扫描。
    public static func tokenize(_ code: String, language: String = "") -> [PureReadCodeToken] {
        let units = Array(code.utf16)
        let n = units.count
        guard n > 0 else { return [] }

        let lang = language.lowercased()
        let isSQL = lang == "sql" || lang == "sqlite" || lang == "mysql" || lang == "postgres" || lang == "postgresql"
        let isJSON = lang == "json" || lang == "jsonc" || lang == "json5"
        let allowHashComment = hashCommentLanguages.contains(lang)
        let allowDashComment = dashCommentLanguages.contains(lang)

        var tokens: [PureReadCodeToken] = []
        tokens.reserveCapacity(min(256, n / 6))

        @inline(__always)
        func isIdentStart(_ u: UInt16) -> Bool {
            (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F // A-Z a-z _
        }

        @inline(__always)
        func isIdentPart(_ u: UInt16) -> Bool {
            isIdentStart(u) || (u >= 0x30 && u <= 0x39) // + 0-9
        }

        @inline(__always)
        func isDigit(_ u: UInt16) -> Bool {
            u >= 0x30 && u <= 0x39
        }

        @inline(__always)
        func isHexDigit(_ u: UInt16) -> Bool {
            isDigit(u) || (u >= 0x41 && u <= 0x46) || (u >= 0x61 && u <= 0x66)
        }

        var i = 0
        while i < n {
            let u = units[i]

            // 1. Line comment: //
            if u == 0x2F, i + 1 < n, units[i + 1] == 0x2F {
                let start = i
                i += 2
                while i < n && units[i] != 0x0A { i += 1 }
                tokens.append(PureReadCodeToken(kind: .comment, range: NSRange(location: start, length: i - start)))
                continue
            }

            // 2. Block comment: /* ... */
            if u == 0x2F, i + 1 < n, units[i + 1] == 0x2A {
                let start = i
                i += 2
                while i + 1 < n && !(units[i] == 0x2A && units[i + 1] == 0x2F) { i += 1 }
                i = (i + 1 < n) ? (i + 2) : n
                tokens.append(PureReadCodeToken(kind: .comment, range: NSRange(location: start, length: i - start)))
                continue
            }

            // 3. Hash comment (# ...) or preprocessor (#if / #include / #define)
            if u == 0x23 {
                let start = i
                if allowHashComment || (lang.isEmpty && (i + 1 >= n || units[i + 1] == 0x20 || units[i + 1] == 0x21)) {
                    i += 1
                    while i < n && units[i] != 0x0A { i += 1 }
                    tokens.append(PureReadCodeToken(kind: .comment, range: NSRange(location: start, length: i - start)))
                    continue
                } else if i + 1 < n && isIdentStart(units[i + 1]) {
                    i += 2
                    while i < n && isIdentPart(units[i]) { i += 1 }
                    tokens.append(PureReadCodeToken(kind: .attribute, range: NSRange(location: start, length: i - start)))
                    continue
                }
            }

            // 4. SQL / Lua line comment: --
            if allowDashComment, u == 0x2D, i + 1 < n, units[i + 1] == 0x2D {
                let start = i
                i += 2
                while i < n && units[i] != 0x0A { i += 1 }
                tokens.append(PureReadCodeToken(kind: .comment, range: NSRange(location: start, length: i - start)))
                continue
            }

            // 5. String literals: "...", """...""", '...', `...`
            if u == 0x22 {
                let start = i
                if i + 2 < n && units[i + 1] == 0x22 && units[i + 2] == 0x22 {
                    i += 3
                    while i + 2 < n && !(units[i] == 0x22 && units[i + 1] == 0x22 && units[i + 2] == 0x22) {
                        if units[i] == 0x5C { i += 1 }
                        i += 1
                    }
                    i = (i + 2 < n) ? (i + 3) : n
                } else {
                    i += 1
                    while i < n && units[i] != 0x22 && units[i] != 0x0A {
                        if units[i] == 0x5C && i + 1 < n { i += 2 } else { i += 1 }
                    }
                    if i < n && units[i] == 0x22 { i += 1 }
                }
                var kind: PureReadCodeTokenKind = .string
                if isJSON {
                    var look = i
                    while look < n && (units[look] == 0x20 || units[look] == 0x09) { look += 1 }
                    if look < n && units[look] == 0x3A {
                        kind = .attribute
                    }
                }
                tokens.append(PureReadCodeToken(kind: kind, range: NSRange(location: start, length: i - start)))
                continue
            }

            if u == 0x27 {
                // Single-quoted string (must close on same line so Rust lifetimes like 'a aren't swallowed)
                let start = i
                var j = i + 1
                var closed = false
                while j < n && units[j] != 0x0A {
                    if units[j] == 0x5C && j + 1 < n {
                        j += 2
                        continue
                    }
                    if units[j] == 0x27 {
                        j += 1
                        closed = true
                        break
                    }
                    j += 1
                }
                if closed {
                    tokens.append(PureReadCodeToken(kind: .string, range: NSRange(location: start, length: j - start)))
                    i = j
                    continue
                }
            }

            if u == 0x60 {
                let start = i
                i += 1
                while i < n && units[i] != 0x60 {
                    if units[i] == 0x5C && i + 1 < n { i += 2 } else { i += 1 }
                }
                if i < n && units[i] == 0x60 { i += 1 }
                tokens.append(PureReadCodeToken(kind: .string, range: NSRange(location: start, length: i - start)))
                continue
            }

            // 6. Attributes / decorators: @MainActor, @property
            if u == 0x40, i + 1 < n, isIdentStart(units[i + 1]) {
                let start = i
                i += 2
                while i < n && isIdentPart(units[i]) { i += 1 }
                tokens.append(PureReadCodeToken(kind: .attribute, range: NSRange(location: start, length: i - start)))
                continue
            }

            // 7. Numbers
            if isDigit(u) && (i == 0 || !isIdentPart(units[i - 1])) {
                let start = i
                if u == 0x30, i + 1 < n, (units[i + 1] == 0x78 || units[i + 1] == 0x58) {
                    i += 2
                    while i < n && (isHexDigit(units[i]) || units[i] == 0x5F) { i += 1 }
                } else {
                    i += 1
                    while i < n && (isDigit(units[i]) || units[i] == 0x5F || units[i] == 0x2E) {
                        if units[i] == 0x2E && (i + 1 >= n || !isDigit(units[i + 1])) { break }
                        i += 1
                    }
                    if i < n && (units[i] == 0x65 || units[i] == 0x45) {
                        var expIdx = i + 1
                        if expIdx < n && (units[expIdx] == 0x2B || units[expIdx] == 0x2D) { expIdx += 1 }
                        if expIdx < n && isDigit(units[expIdx]) {
                            i = expIdx + 1
                            while i < n && isDigit(units[i]) { i += 1 }
                        }
                    }
                }
                tokens.append(PureReadCodeToken(kind: .number, range: NSRange(location: start, length: i - start)))
                continue
            }

            // 8. Identifiers -> keyword / type
            if isIdentStart(u) {
                let start = i
                i += 1
                while i < n && isIdentPart(units[i]) { i += 1 }
                let len = i - start
                let word = String(decoding: units[start..<i], as: UTF16.self)
                if isJSON {
                    if word == "true" || word == "false" || word == "null" {
                        tokens.append(PureReadCodeToken(kind: .keyword, range: NSRange(location: start, length: len)))
                    }
                } else if isSQL && sqlKeywords.contains(word.lowercased()) {
                    tokens.append(PureReadCodeToken(kind: .keyword, range: NSRange(location: start, length: len)))
                } else if baseKeywords.contains(word) {
                    tokens.append(PureReadCodeToken(kind: .keyword, range: NSRange(location: start, length: len)))
                } else if primitiveTypes.contains(word) {
                    tokens.append(PureReadCodeToken(kind: .type, range: NSRange(location: start, length: len)))
                } else if len >= 2, units[start] >= 0x41 && units[start] <= 0x5A,
                          units[(start + 1)..<i].contains(where: { $0 >= 0x61 && $0 <= 0x7A }) {
                    // PascalCase type identifier (e.g. String, UIView, NSRange)
                    tokens.append(PureReadCodeToken(kind: .type, range: NSRange(location: start, length: len)))
                }
                continue
            }

            i += 1
        }

        return tokens
    }
}

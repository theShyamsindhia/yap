import Foundation

/// The words a glide can spell: common English, most frequent first.
///
/// One string literal, so it costs no file read and no bundle lookup: `YapGlideLexicon`
/// parses it once, the first time a finger glides. The list was written for Yap and is in
/// no particular corpus's order: it is grouped into tiers of roughly equal frequency, each
/// headed by `#` and the rank the decoder gives every word in it. The first tier is in
/// order word by word, and its header is `#0`.
///
/// A word is written the way it should be typed: `I'm`, `Monday`, `iPhone`. What the
/// finger traces is its letters alone, without case, apostrophes or hyphens.
enum YapGlideWordList {
    static let wordCount = 5720

    static let source = """
    #0
    the I to you a and it is that of in me my for on have be this so not what do with just I'm but
    are was we like at know can your all no don't it's get if up about out will one go how yeah OK
    okay good now they he there got want think time see here right when from or she too well oh yes
    come her him his them then did an as by back going really why been had would could should who
    some more need love thanks thank hey hi hello sorry please day today tomorrow tonight night
    morning work home way make take let say said tell look much very still even sure great thing
    things something anything nothing everything someone anyone everyone people man over off again
    never always maybe also only were has am can't that's didn't I'll you're we're they're he's
    she's there's what's let's won't isn't doesn't wasn't I've you've we've I'd you'll haven't
    aren't couldn't wouldn't shouldn't lol haha yep nope
    #320
    our us their its than because any these those into after before first last next new old little
    big long down give call talk feel help wait keep try find made mean does doing done being having
    where which while through around many most other another every each few lot bit week year month
    hour minute life world house place school friend friends family mom dad baby guys guy girl boy
    kid kids name number phone money job car food water room door game show movie music book story
    word words question answer idea plan problem reason fact point part end start side case kind
    sort stuff soon later already yet ever once twice together alone away far near late early fast
    slow hard easy nice bad better best worse worst fine cool fun funny happy sad mad tired sick
    busy free ready real true wrong whole half full enough two three four five six seven eight nine
    ten hundred thousand million second minutes hours days weeks months years Monday Tuesday
    Wednesday Thursday Friday Saturday Sunday weekend January February march April may June July
    August September October November December meeting meet met saw seen heard hear listen watch
    watching read write wrote written send sent text called calling message email mail reply check
    checked knew known thought thinking believe hope hoping guess wonder remember forget forgot
    understand understood agree seems seem looks looking sounds sound feels feeling felt works
    working worked play playing played run running ran walk walking drive driving drove ride fly eat
    eating ate drink drinking sleep sleeping wake woke live living lived stay staying stayed leave
    leaving left arrive coming came went gone goes getting gets taking took taken takes makes making
    gives giving gave given tells telling told says saying asks ask asked asking needs needed wants
    wanted loved likes liked hate use used using uses buy bought sell sold pay paid cost spend spent
    bring brought put set sit stand stop stopped started finish finished begin began open opened
    close closed turn turned move moved change changed happen happened happens showed pick picked
    hold held lose lost win won miss missed missing wish care cares worry worried mind matter
    matters
    #900
    able above across actually against ago ahead almost along although among anyway apart aside
    between beyond both during either else especially except however instead least less might must
    neither nor often perhaps probably quite rather since though till toward towards under unless
    until upon whether within without whatever whenever wherever whoever whose whom myself yourself
    himself herself itself ourselves themselves mine yours hers ours theirs anybody everybody
    somebody nobody anywhere everywhere somewhere nowhere anymore somehow sometimes someday
    otherwise definitely absolutely exactly totally completely basically honestly seriously
    literally obviously apparently hopefully finally suddenly usually normally generally recently
    lately currently immediately eventually quickly slowly easily nearly barely hardly simply truly
    certainly clearly directly possibly likely unfortunately fortunately welcome cheers congrats
    congratulations awesome amazing wonderful beautiful perfect excellent fantastic lovely sweet
    cute pretty gorgeous brilliant incredible terrible horrible awful crazy weird strange
    interesting boring exciting excited glad proud lucky afraid scared nervous angry upset annoyed
    annoying confused surprised curious serious meetings schedule scheduled calendar appointment
    deadline project projects team teams client clients customer customers company business office
    boss manager colleague report reports document documents file files folder link links update
    updates updated review reviewed feedback notes note agenda presentation proposal contract budget
    invoice payment order orders delivery shipping address account password login website site page
    app apps application software computer laptop keyboard screen mouse printer internet Wi-Fi
    network server data database code bug fix fixed issue issues test tests testing release version
    feature features design designer developer engineer engineering product marketing sales support
    service services yesterday afternoon evening noon midnight breakfast lunch dinner coffee tea
    beer wine pizza burger chicken rice bread cheese salad soup fruit apple apples banana orange
    milk sugar salt egg eggs meat fish cake chocolate cookie cookies snack restaurant kitchen cook
    cooking cooked hungry thirsty delicious mother father parents brother sister son daughter wife
    husband girlfriend boyfriend uncle aunt cousin grandma grandpa grandmother grandfather child
    children woman women men person adult teenager neighbor roommate partner couple wedding birthday
    party holiday vacation trip travel traveling flight airport hotel beach mountain lake river park
    city town country state street road bridge building apartment bedroom bathroom garden yard
    garage store shop mall market bank hospital doctor nurse dentist church library gym pool station
    bus train plane taxi bike boat truck ticket tickets passport quick swipe swiping type typing
    typed tap tapping click clicked press pressed scroll search searching download upload install
    share shared post posted comment comments follow following picture pictures photo photos video
    videos camera image images audio voice song songs album band concert dance dancing sing singing
    art artist paint painting draw drawing color colors red blue green yellow black white brown pink
    purple gray grey gold silver light dark bright weather rain raining rainy snow snowing sunny
    cloudy windy storm hot cold warm temperature summer winter spring fall autumn season sun moon
    star stars sky cloud wind fire ice earth ocean sea island forest tree trees flower flowers grass
    plant plants animal animals dog dogs cat cats bird birds horse cow pig bear lion tiger monkey
    rabbit snake body head face eye eyes ear ears nose mouth lip lips tooth teeth tongue hair neck
    shoulder arm arms hand hands finger fingers leg legs foot feet knee chest stomach heart brain
    blood skin bone health healthy pain hurt hurts headache fever cough medicine pill ill rest
    exercise
    #2000
    accept accepted access accident according act action active activity actual add added adding
    addition additional admit advance advantage advice affect afford age agency agent agreed
    agreement air alive allow allowed alright alternative amount analysis ancient anger announce
    annual answered anxiety apologize appear appeared apply approach appropriate approve area argue
    argument army arrange arrived article asleep aspect assume attack attempt attend attention
    attitude attract audience author authority available average avoid awake award aware background
    badly bag balance ball bar base based basic basis battery battle beat became become becomes
    becoming bed behind belief belong below belt bench bend benefit beside besides bet bigger
    biggest bill birth bite bitter blame blank blind block blow board boil bomb bonus border bored
    born borrow bother bottle bottom bowl box branch brand brave break breaking breath breathe brief
    broad broke broken brush build built bunch burn burned bury button buying cabinet cable calm
    camp campaign cancel cancelled cancer candidate candy cap capable capital captain capture card
    career careful carefully carry carrying cash catch caught cause caused ceiling celebrate cell
    center central century certain chain chair challenge champion chance channel chapter character
    charge charged charity chart chase cheap cheat cheek chief choice choose chose chosen circle
    citizen claim class classes classic classroom clean cleaning clear clever climb clock closer
    closet clothes club clue coach coast coat collect collection college combination combine comfort
    comfortable command commercial commit committee common communicate communication community
    compare competition complain complete completed complex concern concerned condition conference
    confidence confident confirm confirmed conflict connect connected connection consider considered
    constant contact contain content contest context continue continued control conversation
    convince copy corner correct count counter county courage course court cover covered crash
    create created creative credit crew crime criminal crisis critical cross crowd cry crying
    culture cup current curve custom cut cycle daily damage danger dangerous dare date dated dead
    deal dealing dear death debate debt decade decide decided decision deep deeply defeat defend
    defense define degree delay delete deliver demand department depend depends depression describe
    described description desert deserve desk despite destroy detail details determine develop
    developed development device die died diet difference different difficult difficulty dig digital
    direction director dirt dirty disagree disappear disappointed disaster discover discuss
    discussion disease dish distance district divide division divorce double doubt dozen draft drag
    drama dream dreams dress dressed drop dropped drug drugs drunk dry due dumb dust duty eager earn
    earlier easier east eastern economic economy edge edit editor education effect effective effort
    eighteen eighty elected election electric element eleven elsewhere embarrassed emergency emotion
    emotional employee empty encourage ending enemy energy engine enjoy enjoyed enormous enter
    entire entirely entry environment equal equipment error escape essay essential establish estate
    estimate event events everyday evidence evil exact exam example excuse executive exist expect
    expected expensive experience experiment expert explain explained explanation express expression
    extra extreme extremely fail failed failure fair fairly faith fake fallen false familiar famous
    fan fancy farm farmer fashion fat fate fault favor favorite fear federal fee feed fellow female
    fence festival fewer field fifteen fifth fifty fight fighting figure fill filled film final
    finance financial finding firm fit flag flat flavor float floor flow focus fold folks force
    foreign forever forgive form formal former forth fortune forty forward found foundation fourth
    frame frankly freedom freeze fresh fridge friendly friendship front frozen frustrated fuel fully
    function fund funds funeral furniture further future gain gallery garbage gas gate gather gear
    general generation gentle gentleman gift glass global glove goal god gods golden golf goodbye
    goodness government grab grade graduate grand grant grateful greater greatest ground group
    groups grow growing grown growth guarantee guard guest guests guide guilty gun habit handle hang
    hanging happening happiness harder hat heading heat heaven heavy height hero hidden hide high
    higher highest highly highway hill hire hired history hit hole holy honest honey honor hook host
    hotter household huge human humans humor hung hunt hurry ideal ideas identify identity ignore
    illegal imagine impact importance important impossible impress impressed improve improvement
    include included including income increase indeed independent indicate individual industry
    influence inform information initial injury inner innocent inside insist instance instant
    insurance intend intention interest interested international interview introduce invest
    investment invite invited involve involved iron item items jacket jail jeans join joined joint
    joke jokes journal journey joy judge juice jump jumped junior jury justice keen key keys kick
    kicked kill killed killing kinda king kiss kit knife knock knowledge lab labor lack lady laid
    land language large largely larger largest laugh laughing launch law laws lawyer lay layer lazy
    lead leader leaders leadership leading league learn learned learning leather led legal lemon
    lend length lesson lessons letter letters level liar lie lies lift limit limited line lines list
    listed listening load loan local location lock locked lonely longer loose lord loss loud lover
    low lower luck lying machine magazine magic main mainly maintain major majority male manage
    management manner map mark marriage married marry mass master match material math maximum meal
    meaning meant meanwhile measure media medical medium member members memory mental mention
    mentioned menu mess metal method middle mile miles military minimum minor mirror mistake
    mistakes mix mixed mobile model modern moment moments mood moral mostly motion movement movies
    moving murder muscle museum mystery nail narrow nasty nation national native natural naturally
    nature nearby neat necessary negative neighborhood net neutral news newspaper nicely nights
    nineteen ninety noise none normal north northern notebook notice noticed novel nowadays nuclear
    numbers object obvious occasion occur odd offer offered officer official oil older oldest online
    onto operate operation opinion opportunity opposite option options ordered ordinary organization
    organize original others ought outside oven overall owe own owned owner pace pack package packed
    pair pale pan panel pants paper paragraph pardon parent parking particular particularly partly
    pass passed passing passion past path patient pattern pause peace pen pencil per percent
    perfectly perform performance period permanent permission personal personality personally
    perspective phrase physical piano piece pieces pile pilot pipe pitch plain planet planned
    planning plastic plate platform player players pleasant pleased pleasure plenty plus pocket poem
    poet poetry police policy political politics poor pop popular population position positive
    possibility possible pot potential pound pour poverty powder power powerful practical practice
    pray prayer prefer pregnant prepare prepared presence present president pressure pretend prevent
    previous previously price pride primary prince princess principal principle print prior prison
    private prize process produce production profession professional professor profit program
    progress promise promised proof proper properly property protect protection prove provide
    provided public pull pulled punch pure purpose push pushed quality quarter queen questions quiet
    quietly quit quote race radio raise raised random range rare rarely rate rating raw reach
    reached react reaction reader reading reality realize realized reasonable reasons receive
    received recent recognize recommend record recover reduce refer reference reflect refuse regard
    regardless region regret regular regularly relate related relation relationship relative relax
    relief religion religious rely remain remains remind remote remove rent repair repeat replace
    represent request require required research respect respond response responsibility responsible
    result results return returned reveal rich rid ring rise risk rock role roll roof root rope
    rough round route routine row royal rude ruin rule rules rush sacrifice safe safety sake salary
    sale sample sand satisfied sauce save saved saving scale scene scheme science scientist score
    scratch scream script seat secret secretary section secure security seed seek seeing select self
    senior sense sensitive sentence separate series servant serve served session setting settle
    seventeen seventy several severe shade shadow shake shall shame shape sharp sheet shelf shell
    shelter shift shine ship shirt shock shocked shoe shoes shoot shooting shopping shore short shot
    shout shower shut shy sight sign signal signed significant silence silent silly similar simple
    single sink sir situation sixteen sixty size skill skills skip slight slightly slip smart smell
    smile smiled smoke smooth soap social society soft soil soldier solid solution solve somewhat
    sorts soul source south southern space spare speak speaker speaking special specific
    specifically speech speed spell spirit spite split spoke spoken sport sports spot spread square
    stable staff stage stairs stake standard standing stare starting statement status steal steel
    step steps stick stock stole stolen stone stood storage straight stranger strategy stream
    strength stress stretch strike string strong stronger strongly structure struggle stuck student
    students studied studies studio study studying stupid style subject success successful such
    sudden suffer suggest suggestion suit suitable super supply suppose supposed surely surface
    surgery surprise surround survive suspect swear sweat swim swimming switch symbol system systems
    table tail tale talent talked talking tall tank tape target task taste taught tax taxes teach
    teacher teachers teaching tear tears technical technique technology teen television temporary
    tend term terms terribly texted texting theater theme theory therapy therefore thick thin
    thirteen thirty thoughts threat threw throat throughout throw thrown thus tie tight tiny tip
    title toe toilet tone tool tools top topic total touch touched tough tour tower toy track trade
    tradition traditional traffic trail training transfer transport trash treat treatment trial
    trick tried trouble trust truth trying tube tune turns twelve twenty twin types typical ugly
    ultimately unable understanding unfair uniform union unique unit united universe university
    unknown unlike unlikely unusual upper upstairs urgent useful useless user users usual valley
    valuable value values variety various vast vehicle victim view village violence violent virus
    vision visit visited visitor visual vote wage waited waiting walked wall wallet wander war warn
    warning wash waste watched wave weak wealth weapon wear wearing weigh weight west western wet
    wheel whereas whisper wide wild willing window wing winner wire wise wished witness wood wooden
    wore worker workers worn worries worth wound wrap writer writing yell young younger youngest
    youth zero zone gonna wanna gotta wow oops yay dude bro sis babe buddy pal mate y'all he'll
    she'll they'll it'll that'll who's where's when's how's here's they've would've could've
    should've might've must've he'd she'd they'd we'd you'd weren't hasn't hadn't emails emailed
    offline username profile settings notification notifications messages messaged chat chatting
    inbox attachment attached forwarded replied subscribe accounts sync backup restore reset upgrade
    charger charging Bluetooth headphones microphone mic screenshot selfie emoji meme viral blog
    podcast streaming playlist YouTube Google Facebook Instagram Twitter WhatsApp Snapchat TikTok
    Netflix amazon iPhone iPad Android Samsung Microsoft windows mac MacBook zoom slack Gmail Uber
    Spotify PayPal LinkedIn Reddit
    #2600
    America American Americans England English British Britain London Europe European France French
    Paris Germany German Italy Italian Spain Spanish China Chinese Japan Japanese India Indian
    Canada Canadian Mexico Mexican Australia Australian Russia Russian Africa African Asia Asian
    Ireland Irish Scotland Scottish California Texas Florida Chicago Boston Washington Christmas
    Easter Halloween Thanksgiving Jesus Christian Catholic Muslim Jewish John James Michael David
    Robert William Richard Thomas Paul George Peter Chris Mike Tom Bob Jim Joe Dan Sam Ben Jack Matt
    Steve Kevin Brian Jason Ryan Adam Alex Nick Tim Andrew Daniel Josh Jake Luke max Mary Sarah Lisa
    Anna Emma Emily Kate Katie Jessica Jennifer Amy Laura Rachel Jane Julie Karen Linda Susan Maria
    Sophie Olivia Hannah grace Lucy Ella Mia Raj
    #4000
    accepting achieve achieved achievement acting actions activities actor actress adds admire adopt
    adopted adults advanced adventure advertising advise affair affected agencies agents agrees aid
    aim aircraft alarm alcohol alert alien allows ally aloud alphabet amazed amazingly ambition
    ambulance amounts amused analyze angel angle ankle anniversary announced announcement annoy
    answers anxious apartments apologies apology appeal appearance appears applied applying
    appreciate appreciated approached approval approved architect areas arguing arguments armed
    arrangement arrest arrested arrival arrives arrow articles artificial artists ashamed assault
    assembly assess asset assigned assignment assist assistance assistant associate association
    assumed assuming assure athlete atmosphere attacked attempted attending attractive auction
    authors auto automatic automatically avenue awards awareness awkward babies backed backwards
    bacon bake baked baking balanced balloon ban bands bang banks bark barrier baseball basement
    basket basketball bat bath bay beans beard beast beating beauty bedtime bee beef begins begun
    behave behavior beings believed believes bell belongs beloved beneath benefits betting bible bid
    bills bin biology bites blade blanket bleed bleeding bless blessed blessing blew blocked blocks
    blonde bloody blown boards boats bodies bold bond bones books boom boot boots bothered bottles
    bounce bound boundary bow boxes boys bra brains brake branches brands breaks breast breathing
    breeze brick bride briefly brings broadcast brothers browser bubble bucket bugs builder
    buildings builds bullet bump burden burning burst buses bush businesses butter butterfly buttons
    buyer buys cab cabin cafe cage cakes calculate calls calmly cameras campus candle candles
    capacity caps captured cards cared careers careless caring carpet carried carries carrot cars
    cart cartoon cases cast castle casual catches category cattle causes causing cave celebration
    cells cent cents ceremony chains chairs chairman chances changes changing chaos chapters
    characters charges charm charming cheaper cheating checking checks cheer cheerful chef chemical
    chemistry chew chill chilling chin chip chips choices choosing chop chores Christ chuckle
    cigarette cinema circumstances cities citizens civil claimed claims clap classical clay cleaned
    cleaner clerk clicks cliff climate climbing clinic clip clocks closely closes closing cloth
    clothing clouds clown clubs clues clumsy coaches coal codes coin coins collapse collar
    colleagues collected collecting colleges colored column comb combat comedy comes comic commander
    commented commission commitment committed communities companies companion comparison compete
    competitive complaint complaints complicated component compose computers concentrate concept
    concerns conclude conclusion concrete conditions conduct confess confession confuse confusing
    confusion congress connections conscious consequence consequences considering consistent
    constantly construction consult consumer contacts contained contains contemporary contents
    continues contracts contrast contribute contribution controlled controls convenient convention
    conversations convert convinced cooks cooler cop cope copies cops core corn corporate
    corporation correctly costs cottage cotton couch council counted counting countries counts
    couples courses courts cousins covers crack cracked craft crashed crawl cream creates creating
    creation creature creatures credits creepy cried cries crimes criticism crop crossed crossing
    crown cruel cruise crush crushed crystal cultural cups cure curly currency curse curtain customs
    cuts cutting daddy dairy damaged damp danced dancer dangers dared dares darker darkness darling
    dash dates dating daughters dawn deadly deaf dealer deals dearly deaths debts decades decent
    decides deciding decisions deck declare decline decorate decrease deeper deer defeated defined
    definite definition degrees delayed delicate delight delighted delivered delivering democracy
    demands demonstrate denied dental deny depart departure depending deposit depressed depth
    describes deserved deserves designed designs desire desperate desperately dessert destination
    destroyed destruction detailed detect detective determined developing devices devil diagnosis
    diamond diary dice dictionary differences differently dining dinosaur direct directed directions
    disabled disagreement disappeared disappointing disappointment disc discipline discount
    discovered discovery discussed discussing diseases dishes dislike dismiss display distant
    distinct distracted distribution disturb dive divided doctors doll dollar dollars domestic
    dominate donate donation doors dose dot doubled doubts downstairs downtown dozens dragged dragon
    drain dramatic drank drawer drawn dreamed dreaming dresses drew dried drill drinks driven driver
    drivers drives drops drown drum drums duck dull dump dying eagle earned earnings earrings
    earthquake ease eaten eats echo edges edited edition educated educational effectively effects
    efficient efforts elderly electrical electricity electronic elegant elementary elements elephant
    elevator eliminate embarrass embarrassing emerge emotions emphasis empire employ employed
    employees employer employment enable encounter encouraged ended endless ends enemies engage
    engaged engagement engines enjoying enjoys enters entertain entertainment enthusiasm entrance
    envelope envy episode episodes equally era errors escaped essentially established estimated
    ethnic evaluate evenings evolution examination examine examined examples exams exceed exception
    exchange excitement exclude excuses execute exercises exhausted exhibit exhibition existed
    existence existing exists exit expand expansion expectations expecting expects expense expenses
    experienced experiences experts explains explaining explode explore explosion expose exposed
    exposure extend extended extension extent external extraordinary eyebrows fabric faced faces
    facility facing factor factors factory facts fade failing fails faint fairy faithful falling
    falls fame families fans fantasy fare farmers farther fascinating fashioned faster fastest fatal
    fathers faults favorites favour feared fears feather featured fed feeding feelings fees fell
    fiction fields fierce fighter fights figured figures filing filling films filter finals finds
    fined finest finishing fired fires firmly fishing fist fits fitting fixing flame flames flash
    flashlight flew flies flip flood flour flu fluid flying foam fog folded folding followed
    follower followers follows fond fool foolish football forbid forced forces forecast forehead
    forests forgave forgetting forgiven forgotten fork formed forms formula fort fortunate fought
    fountain fox fraction frames frank fraud freak freely freezer freezing frequency frequent
    frequently freshman fried fries frighten frightened frog fruits frustrating frustration fry
    fulfill funding funniest fur furious furthermore gained gains galaxy gambling gamer games gang
    gap garlic gasoline gathered gathering gay gaze gender gene generate generous genetic genius
    genre gentlemen gently genuine germ gesture ghost giant gifted gifts giggle girlfriends girls
    glance glasses glimpse globe glory glow glue goals goat goods gossip governor gown grabbed
    graceful grades gradually graduated graduation grain grammar grandchildren grandparents grandson
    grapes graph grasp grave gravity greatly greedy greet greeting grew grief grill grin grip
    grocery groceries gross grounds grows guardian guards guessed guessing guidance guided guilt
    guitar gum guns gut habits hall hallway hammer handed handful handing handled handsome
    handwriting handy hangs happier happiest happily harbor hardest hardware harm harmful harmony
    harsh harvest hated hates hatred haul haunted hawk headed headline headquarters heads heal
    healing heap hearing hearts heated heating heavily heel helmet helped helpful helping helps
    hence herb herd heritage heroes hesitate hid hiding highlight hiking hills hint hip hiring
    historic historical hits hobby hockey holder holding holds holes holidays hollow homeless homes
    hometown homework honeymoon hood hop hoped hopes horizon horn horror horses hosted hostile hosts
    hotels housing hug hugged hugs humble humid hunter hunting hurricane hurried hurting husbands
    hut icon ideally identical identified ignored illness illustrate imagination imagined imaginary
    immediate immigrant impatient implement imply import imported impression impressive improved
    improving inch inches incident inclined includes increased increases increasing increasingly
    incredibly independence index indicated industrial inevitable infant infection inflation
    informal informed ingredient ingredients inherit initially initiative injured injuries ink inn
    innocence innovation input inquiry insane insect insects insert insight inspect inspector
    inspiration inspire inspired installed instantly institution instruction instructions instructor
    instrument instruments insult intelligence intelligent intended intense intensity interaction
    interests interfere interior internal interpret interrupt interval interviews intimate
    introduced introduction invasion invent invented invention investigate investigation investor
    invisible invitation inviting involvement ironic irony islands isolated issued jaw jazz jealous
    jeep jelly jet jewelry jobs jog jogging joining jointly joking journalist judgment juicy jumping
    jungle junk jurisdiction justify keeping keeps kept kettle keyboards kicking kidding kidnap
    kills kilometer kinds kingdom kisses kissed kissing kitten knees knelt knight knit knob knocked
    knocking knot knowing knows label labels laboratory ladder ladies lamp landed landing landlord
    landscape lane languages lap laser lasted lasting latest latter laughed laughs laughter laundry
    lawn lawsuit lawyers layers layout leaf leak lean leaned leap learns lease leaves lecture legend
    lemonade lender lending lens lesser lets liberal liberty license lick lid lifestyle lifetime
    lifted lighter lighting lightly lightning lights likewise limb limits linked liquid listener
    lists lit literature litter lively liver lives loaded loads lobby locate located locations lodge
    log logic logical lone loneliness longest looked loop lorry loser loses losing losses lots
    loudly lounge lovers loves loving lowest loyal loyalty luckily luggage lump lungs luxury lyrics
    madam madness magical magnificent maid mailed mailbox maintained maintenance makeup maker males
    mama manages managed managing mankind manual manufacture maps marathon marble marked marker
    markets marks mask massage massive masters matched matches materials mathematics mature mayor
    meals meaningful means measured measures mechanic mechanical medal medication meets melt melted
    membership memories mentally mentor merchant mercy mere merely merry messed messy meter methods
    midst mighty mild mill mineral minimal minister ministry minority miracle miserable misery
    misses mission mistaken misunderstand mixture mob mode models moderate modest modify moisture
    molecule mommy moms monitor monster monthly monument moods moreover mornings mortgage motel
    mothers motivate motivation motor motorcycle mount mountains mounted moves mud multiple mum
    murdered muscles mushroom musical musician mutual mysterious myth naive named namely names nap
    napkin narrative nationwide naughty navy nearest neatly necessarily necessity necklace needle
    needing negotiate negotiation neighbors neighbour nephew nerve nerves nest networks nevertheless
    newly newspapers nicer nicest niece nightmare nod nodded noisy nominate nonsense notion novels
    nurses nut nuts nutrition obey objects objection objective obligation observe observed
    observation obtain obtained occasional occasionally occupation occupied occupy occurred occurs
    odds offense offensive offering offers offices officers officially olive Olympic onion ongoing
    opening openly opens opera operated operating operations operator opinions opponent opposed
    opposition optimistic oral orchestra organ organic organizations organized origin originally
    orphan outcome outdoor outdoors outer outfit outline output outstanding overcome overnight
    overseas overwhelmed owed owes owners ownership oxygen Pacific packing pad pages painful painted
    painter paintings pairs palace palm pancake panic papers parade paradise parallel parcel parked
    parks parliament participant participate particles parties partners partnership parts passage
    passenger passengers passes passionate pasta paste pastor patch patience patients patrol
    patterns pavement paw paying payments pays peaceful peak peanut pear peas peer pence pension
    pepper perceive percentage perception performed performing perfume permit persons persuade pet
    pets phase phenomenon philosophy phones photograph photographer photography phrases physically
    physician physics picking picks picnic pictured pie pigs pillow pills pin pine pint pioneer
    pipes pit pity placed places plains planes planets plans planted plates playground plays plaza
    plea pleasing pledge plot plug plumber pockets poems pointed pointing points poison poke pole
    policeman policies polish polite politician politicians poll pollution pond pony pools popcorn
    pope pork port portion portrait pose posed positions possess possession possibilities posts
    potato potatoes pounds poured pouring powers practically practices practicing praise prayed
    prayers praying precious precise precisely predict prediction preference pregnancy preparation
    preparing prescription presented presents preserve presidential pretending prevented prices
    priest primarily prime principles printed printing priority prisoner prisoners privacy privilege
    prizes problems procedure procedures proceed processes processing produced producer produces
    producing products professionals professors profits programs progressive prohibit prominent
    promises promote promotion prompt pronounce proofs properties propose proposed prospect
    protected protecting protein protest proudly proved proves provides providing province provision
    psychological psychology pub publication publicly publish published publisher pudding pulling
    pulls pulse pump pumpkin punish punishment pup pupil puppy purchase purchased purposes purse
    pursue pursuit pushing puts putting puzzle qualified qualify quantity quarrel quarters queens
    queries query quest questioned queue quicker quickest quilt quitting quiz quotes raced races
    racial racism racist rack rage rail railroad railway rainbow raises raising rally ranch rang
    ranks rap rapid rapidly rat rates ratio rational rays razor reaches reaching reacted reactions
    readers readily reads realistic realise realised realizing realm rear reasonably rebel recall
    receipt receiver receiving reception recipe recipes reckon recognition recognized recommendation
    recommended recorded recording records recovered recovery recruit recycle reduced reduction
    referred refers reflection reform refresh refrigerator refugee refund refused regarding regards
    regime regional register registered registration regulation regulations rehearsal reject
    rejected relating relations relationships relatively relatives relaxed relaxing released
    relevant reliable relieved religions reluctant remained remaining remark remarkable remarks
    remedy remembered remembering reminded reminder removal removed renew rented repaired repeated
    repeatedly replaced replacement replies reported reporter reporting representative republic
    reputation requests requirement requirements requires rescue researcher reservation reserve
    reserved resident residents resign resist resistance resolution resolve resort resource
    resources respected respectively responded responses responsibilities restaurants rested
    restrict restriction resulted resume retail retain retire retired retirement retreat returning
    returns reunion revealed revenge revenue reverse reviews revolution reward rhythm rib ribbon
    rider riding rifle rights rings riot ripe rises rising risks risky rival rivers roads roast rob
    robbery robot rocket rocks rod rode roles rolled rolling romance romantic rooms roots rose roses
    rotten roughly rounds routes rows rub rubber rubbish rug ruined ruler rumor runner runs rural
    rushed rust sack sacred sadly sadness safely sail sailing sailor saint salmon salon sandwich
    sandwiches sang satellite satisfaction satisfy sausage savings scan scandal scares scarf scary
    scattered scenario scenes scent scholar scholarship schools scientific scientists scissors
    scored scores scout screamed screaming screens screw scrub sculpture seal sealed searched seas
    seasons seats secondary seconds secretly secrets sections sector seeds seeking seeks seemed
    segment seize seldom selected selection selfish seller selling sells semester senate senator
    sends sensation senses sensible sentences separated separately sequence sergeant serial servants
    serves serving sessions sets settled settlement setup severely sew sewing shades shadows shaking
    shallow shaped shapes shares sharing shark sharply shave shaved shed sheep sheets shelves
    shepherd sheriff shield shifted shifts shines shiny ships shirts shocking shook shoots shops
    shortly shorts shots shoulders shouted shouting shove showing shown shows shrimp shrink shrug
    shuttle siblings sickness sides sidewalk sigh sighed sights signature signs silk sin sincere
    sincerely singer singers sings sinking sip sisters sites sits sitting situations sizes skate ski
    skiing skilled skinny skirt skull slave sled sleeps sleepy sleeve slept slice slid slide slim
    slipped slippers slope slowed slower smaller smallest smartphone smash smelled smells smiles
    smiling smoked smoking snacks snap sneak sneakers sneeze snowy soak soccer socks soda sofa
    softly solar soldiers sole solely solved solving sons sophisticated sore sorrow sorted souls
    sounded sour sources souvenir spaces spaghetti spared spark speakers speaks specialist species
    specify spectacular speeches spelling spells spending spends spice spicy spider spill spin spine
    spiritual spit splash spoil spokesman sponsor spoon spotted spray spreading springs spy squad
    squeeze stadium stain stamp stands stared staring starts starve starving stated states stations
    statistics statue stays steady steak steam steep steer stem stepped sticks sticky stiff stir
    stocks stones stops stored stores stories stormy stove strain strangers straw strawberry streets
    strengthen stressed stressful stretched strict strictly strikes striking strip stripe stroke
    strongest struck structures struggled struggling stubborn stuffed stumble stunning styles
    subjects submit substance substantial substitute subtle suburb subway succeed succeeded
    successfully sue suffered suffering sufficient suggested suggesting suggestions suggests suicide
    suite suits sum summary summit sunlight sunrise sunset sunshine superior supermarket supervisor
    supper supplies supported supporter supporting supports supreme surf surgeon surprising
    surrender surrounded surrounding survey survival survived survivor suspected suspend suspicion
    suspicious sustain swallow swam swap sweater sweep sweetheart sweetie swept swift swiftly swing
    switched sword swore symbols sympathy symptom symptoms tablet tables tablets tackle tag tags
    tales talents talks taller tapes targets tasks tasted tastes tasty teaches tease teaspoon
    technologies teenage teenagers telephone telescope temper temple temporarily tempt tendency
    tender tennis tense tension tent terrific territory terror terrorist tested texts textbook
    thankful thanked theaters theft themes theories therapist thereby thief thieves thigh thinks
    thirst thorough thoroughly thread threaten threatened threats thrill thrilled throne throwing
    throws thumb thunder tide tidy tied ties tightly tile timber timing tin tips tire tires tissue
    titles toast tobacco toddler toes tolerate toll tomato tomatoes tomb tons toothbrush topics tops
    torn toss totals touches touching tourism tourist tourists tournament towel towns toys traced
    tracks trading traditions tragedy tragic trailer trained trainer trains transaction transform
    transition translate translation transportation trap trapped traveled traveler travels tray
    treasure treated treating treaty tremendous trend trends trials tribe tricks tricky tries
    trigger trim trips triumph troops tropical troubled troubles trousers trucks trunk trusted
    truths tub tuition tumble tummy tuna tunnel turkey turning turtle tutor twins twist twisted
    typically umbrella uncertain uncomfortable unconscious underground underneath understands
    underwear undo unemployed unemployment unexpected unfortunate unhappy unions units universal
    universities unnecessary unpleasant untie untouched unwilling uphold upward urban urge urged
    usage utility utterly vacant vaccine vacuum vague valid vampire van vanilla vanish variable
    variation varied varies vary vase vegetable vegetables vegetarian vehicles veil vein venture
    venue verb verse versions versus vessel veteran via vice victims victory viewed viewer viewers
    views villa villages villain vinegar violation violin virtual virtue visible visiting visitors
    visits vital vitamin vocabulary voices volcano volleyball volume volunteer voted voter voters
    votes voting vow vulnerable wages wagon waist waiter waitress waits waking walks walls wandered
    wanting ward wardrobe warehouse warmer warmly warmth warned warnings warrior wars washed washing
    wasted watches waters waved waves wax ways weakness wealthy weapons wears weary web websites
    weddings weed weekday weekdays weekends weekly weighed weights welfare wells wept whale wheat
    wheels whip whiskey whispered whistle whites wicked widely widow width wildlife willingly winds
    wines wings wink winners winning wins wipe wiped wires wisdom wisely wishes wishing witch
    withdraw witnesses wives wolf wolves wondered wonderfully wondering wonders wool wording workout
    workplace workshop worlds worm worrying worship worthy wounded wrapped wrapping wrist writers
    writes wrongly yacht yawn yearly yelled yelling yoga yogurt youngster youthful yummy zebra zip
    zoo
    """
}

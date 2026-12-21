import Foundation

/// A small static table of what tends to follow a word, for the QuickType bar after a space.
///
/// It is a few kilobytes of string literal, parsed once on first use. Nothing here is
/// learned from the user, and nothing is written anywhere.
public enum YapNextWordTable {
    /// What to offer at the start of a sentence.
    public static let sentenceStarters = ["I", "The", "I'm"]
    /// What to offer after a word the table does not know.
    public static let fallback = ["the", "and", "to"]

    /// Up to three likely next words after `word`, most likely first. Empty when the table
    /// has nothing for it.
    public static func predictions(after word: String) -> [String] {
        table[normalized(word)] ?? []
    }

    static func normalized(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    private static let table: [String: [String]] = {
        var result: [String: [String]] = [:]
        for entry in source.split(separator: "|") {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            // The pronoun is stored lowercase with everything else.
            result[String(parts[0])] = parts[1].split(separator: ",").map { $0 == "i" ? "I" : String($0) }
        }
        return result
    }()

    private static let source = """
    i:am,have,think|i'm:not,going,so|i'll:be,have,get|i've:been,got,never|i'd:like,love,be|\
    you:are,can,have|you're:welcome,not,the|your:own,phone,name|we:are,have,can|we're:going,not,all|\
    they:are,have,were|he:was,is,said|she:was,is,said|it:is,was,would|it's:a,not,the|\
    the:same,first,best|a:lot,few,good|an:hour,email,example|this:is,was,one|that:is,was,the|\
    that's:a,what,the|these:are,days,two|those:are,who,two|there:is,are,was|there's:a,no,nothing|\
    here:is,are,and|here's:the,a,what|what:is,do,are|what's:the,up,your|when:you,i,the|\
    where:are,is,do|who:is,are,was|why:are,is,do|how:are,is,do|which:is,one,was|\
    is:a,the,not|are:you,we,not|was:a,the,not|were:you,not,the|be:a,the,able|\
    been:a,to,in|am:i,not,so|have:a,to,you|has:been,a,to|had:a,to,been|\
    do:you,not,it|does:it,not,the|did:you,not,it|don't:know,have,think|doesn't:matter,have,work|\
    didn't:know,have,get|can:you,i,be|can't:wait,believe,do|could:you,be,not|couldn't:be,find,get|\
    will:be,you,not|won't:be,let,have|would:be,you,have|wouldn't:be,have,want|should:be,i,have|\
    shouldn't:be,have,do|might:be,have,not|must:be,have,not|may:be,have,not|let:me,us,you|\
    let's:go,do,get|go:to,back,for|going:to,on,back|get:a,the,to|got:a,it,to|\
    make:a,sure,it|made:a,it,me|take:a,care,it|see:you,the,it|know:what,how,that|\
    think:i,it,we|thought:it,i,you|want:to,a,you|need:to,a,you|like:a,the,to|\
    love:you,it,the|thank:you,god,goodness|thanks:for,so,a|please:let,send,do|sorry:for,i,about|\
    good:morning,luck,to|great:job,to,day|happy:birthday,to,new|hope:you,to,it|looking:forward,for,at|\
    forward:to,and,the|to:be,the,get|of:the,a,my|in:the,a,my|on:the,my,a|\
    at:the,a,home|for:the,a,me|with:the,a,you|from:the,my,a|by:the,a,my|\
    about:the,it,to|and:the,i,then|or:not,the,a|but:i,it,the|so:i,much,that|\
    if:you,i,it|because:i,of,it|not:sure,a,the|no:problem,one,idea|yes:i,please,it|\
    my:name,phone,own|me:know,to,and|our:own,team,first|their:own,first,new|his:own,first,name|\
    her:own,first,name|all:the,of,right|some:of,time,people|any:of,time,other|more:than,of,time|\
    just:a,got,wanted|very:much,good,well|really:good,want,need|too:much,many,late|also:be,the,have|\
    now:i,that,and|then:i,we,the|today:is,and,i|tomorrow:morning,and,at|tonight:and,at,i|\
    talk:to,about,soon|call:me,you,the|send:me,it,the|give:me,it,you|\
    one:of,more,day|two:of,days,weeks|first:time,of,day|last:night,week,time|next:week,time,year|\
    new:year,one,york|time:to,for,i|day:and,of,i|way:to,i,home|lot:of,more,to|\
    out:of,the,to|up:to,and,with|back:to,in,home|home:and,from,now
    """
}

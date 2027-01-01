import Foundation
import SalahCore
import Testing

/// Salah's text for times and durations. Countdowns, count-ups and "since" text now come
/// from SalahCore's `PrayerDurationFormat` (the app's own formatter moved there, with its
/// tests); these pin that the menu bar and the widgets still read as they did in English,
/// Arabic and French, and that clock times keep Salah's "j:mm a" form.
@Suite("Salah text")
struct SalahTextTests {
  init() { TestEnvironment.configure() }

  let english = SalahText(locale: AppLanguage.english.locale, timeZone: Fixture.timeZone)
  let arabic = SalahText(locale: AppLanguage.arabic.locale, timeZone: Fixture.timeZone)
  let french = SalahText(locale: AppLanguage.french.locale, timeZone: Fixture.timeZone)

  /// The three tiers, rounded down, with "+" for a count-up; the app's formatter gave the
  /// same strings in these languages.
  @Test func durationsKeepTheirTiers() {
    let inputs: [TimeInterval] = [0, 45, 59, 60, 61, 49 * 60, 3_599, 3_600, 3_661, 10_140]
    #expect(
      inputs.map { english.duration($0) }
        == ["0s", "45s", "59s", "1m", "1m", "49m", "59m", "1:00", "1:01", "2:49"])
    #expect(
      inputs.map { arabic.duration($0) }
        == ["٠ث", "٤٥ث", "٥٩ث", "١د", "١د", "٤٩د", "٥٩د", "١:٠٠", "١:٠١", "٢:٤٩"])
    #expect(
      inputs.map { french.duration($0) }
        == ["0s", "45s", "59s", "1min", "1min", "49min", "59min", "1:00", "1:01", "2:49"])
    #expect(english.duration(16 * 60, direction: .elapsed) == "+16m")
    #expect(arabic.duration(45, direction: .elapsed) == "+٤٥ث")
    #expect(english.duration(-5) == "0s")
    #expect(english.duration(3_600, bidiIsolated: true) == "\u{2068}1:00\u{2069}")
  }

  /// The menu bar's countdown and count-up are these durations, bidi-isolated.
  @Test func theMenuBarCountsDownAndUp() {
    let formatter = PrayerDisplayFormatter(timeZone: Fixture.timeZone)
    let start = Fixture.date(13, 0)
    AppLanguageScope.with(.english) {
      #expect(
        formatter.countdown(from: start, to: start.adding(minutes: 49)) == "\u{2068}49m\u{2069}")
      #expect(
        formatter.countUp(from: start, to: start.adding(seconds: 45)) == "\u{2068}+45s\u{2069}")
    }
  }

  /// Clock times keep Salah's form: the locale's short time, with the leading zero a
  /// 24-hour locale writes ("04:11"), bidi-isolated; the compact form drops the period.
  @Test func clockTimesKeepSalahsForm() {
    let fajr = Fixture.time(.fajr)
    let asr = Fixture.time(.asr)
    #expect(english.time(fajr) == "\u{2068}4:11\u{202F}AM\u{2069}")
    #expect(french.time(fajr) == "\u{2068}04:11\u{2069}")
    #expect(french.time(asr) == "\u{2068}15:35\u{2069}")
    #expect(arabic.time(asr) == "\u{2068}٣:٣٥\u{00A0}م\u{2069}")
    #expect(english.compactTime(asr) == "\u{2068}3:35\u{2069}")
  }

  /// Reminder phrases keep each language's word order and unit spacing.
  @Test func reminderPhrases() {
    #expect(english.offsetPhrase(10, before: true) == "\u{2068}10m\u{2069} before")
    #expect(arabic.offsetPhrase(10, before: true) == "قبل \u{2068}١٠ د\u{2069}")
    #expect(french.offsetPhrase(5, before: false) == "\u{2068}5 min\u{2069} après")
  }

  /// A duration written another way keeps the same word order around it, as VoiceOver's
  /// spelled-out one does.
  @Test func reminderPhrasesTakeAnotherDuration() {
    #expect(english.offsetPhrase("10 minutes", before: true) == "10 minutes before")
    #expect(arabic.offsetPhrase("١٠ دقائق", before: true) == "قبل ١٠ دقائق")
    #expect(french.offsetPhrase("5 minutes", before: false) == "5 minutes après")
  }

  /// The voices leave a minus sign out, so VoiceOver gets it as a word wherever a number has
  /// one: at the start, in a sentence, before a word, after a direction mark. Any other
  /// hyphen stays as it is.
  @Test func aMinusSignIsAWordForVoiceOver() {
    func spoken(_ text: String, _ language: AppLanguage = .english) -> String {
      SalahText.spokenMinus(text, locale: language.locale)
    }
    #expect(spoken("−5 min") == "minus 5 min")
    #expect(spoken("-22.9068, -43.1729") == "minus 22.9068, minus 43.1729")
    #expect(spoken("Yours -5 · method −1") == "Yours minus 5 · method minus 1")
    #expect(spoken("from −60 to +60") == "from minus 60 to +60")
    #expect(spoken("− ٣ أيام", .arabic) == "ناقص ٣ أيام")
    #expect(spoken("\u{061C}-٥ د", .arabic) == "\u{061C}ناقص ٥ د")
    // Arabic's word for two ends in "ين" after it, as in "ناقص يومين".
    #expect(spoken("− يومان", .arabic) == "ناقص يومين")
    #expect(
      spoken("قيمتك −دقيقتان · الطريقة −ساعتان", .arabic)
        == "قيمتك ناقص دقيقتين · الطريقة ناقص ساعتين")
    #expect(spoken("\u{2068}−۵\u{2069}", .persian) == "\u{2068}منفی ۵\u{2069}")
    for text in ["", "5 min", "+5 min", "2027-01-02", "10-12", "Port-au-Prince", "A - B"] {
      #expect(spoken(text) == text)
    }
    for text in ["يومان", "بعد دقيقتان", "رمضان"] { #expect(spoken(text, .arabic) == text) }
  }

  /// However the system writes a negative number in a language, its sign is found.
  @Test(arguments: AppLanguage.concreteCases)
  func everyLanguagesMinusSignIsAWord(_ language: AppLanguage) throws {
    let decimal = NumberFormatter()
    decimal.locale = language.locale
    decimal.numberStyle = .decimal
    for written in [
      (-5).formatted(.number.locale(language.locale)),
      (-22.9068).formatted(.number.locale(language.locale)),
      try #require(decimal.string(from: -5)),
    ] {
      let spoken = SalahText.spokenMinus(written, locale: language.locale)
      #expect(spoken.contains { $0.isLetter } && spoken.contains { $0.isNumber }, "\(spoken)")
      #expect(!spoken.contains { "-−".contains($0) }, "\(spoken)")
    }
  }

  /// The word is the one the system itself spells a negative number out with: "minus five".
  @Test(arguments: AppLanguage.concreteCases)
  func theWordForAMinusIsTheSystems(_ language: AppLanguage) throws {
    let speller = NumberFormatter()
    speller.locale = language.locale
    speller.numberStyle = .spellOut
    let five = try #require(speller.string(from: 5))
    #expect(
      SalahText.spokenMinus("−" + five, locale: language.locale) == speller.string(from: -5))
  }

  /// Amounts that can be negative, spelled out for VoiceOver. Arabic counts one and two in the
  /// word itself, and after a minus the word for two changes its ending.
  @Test func amountsForVoiceOverKeepTheirMinus() {
    func minutes(_ counts: [Int], _ language: AppLanguage) -> [String] {
      counts.map { SalahText.spokenMinutes($0, locale: language.locale) }
    }
    func days(_ counts: [Int], _ language: AppLanguage) -> [String] {
      counts.map { SalahText.spokenDays($0, locale: language.locale) }
    }
    #expect(
      minutes([0, 1, 90, -1, -5], .english)
        == ["0 minutes", "1 minute", "90 minutes", "minus 1 minute", "minus 5 minutes"])
    #expect(days([1, 3, -1, -3], .english) == ["1 day", "3 days", "minus 1 day", "minus 3 days"])
    #expect(
      minutes([2, 5, -1, -2, -5, -30], .arabic)
        == [
          "دقيقتان", "٥ دقائق", "ناقص دقيقة", "ناقص دقيقتين", "ناقص ٥ دقائق", "ناقص ٣٠ دقيقة",
        ])
    #expect(
      days([1, 2, 3, -1, -2, -3], .arabic)
        == ["يوم", "يومان", "٣ أيام", "ناقص يوم", "ناقص يومين", "ناقص ٣ أيام"])
    #expect(minutes([-5], .french) == ["moins 5 minutes"])
  }

  /// In every language an amount has its unit, and a negative one a word more than the same
  /// positive one.
  @Test(arguments: AppLanguage.concreteCases)
  func aNegativeAmountDiffersInItsWords(_ language: AppLanguage) {
    for amount in [SalahText.spokenMinutes, SalahText.spokenDays] {
      for count in [1, 2, 3, 5] {
        let positive = amount(count, language.locale)
        let negative = amount(-count, language.locale)
        #expect(positive.contains { $0.isLetter })
        #expect(negative.split(separator: " ").count == positive.split(separator: " ").count + 1)
        #expect(!negative.contains { "-−%".contains($0) }, "\(negative)")
      }
    }
  }

  /// The header's dates follow Figma: the Hijri year has no era, in every language, and
  /// the Arabic Gregorian date has no comma before its year.
  @Test func theHeaderDatesHaveNoEraAndArabicHasNoCommaBeforeTheYear() {
    let date = Fixture.date(13, 19)
    let englishHijri = english.hijri(date, dayOffset: 0)
    #expect(
      [englishHijri.day, englishHijri.month, englishHijri.year] == ["16", "Dhuʻl-Hijjah", "1447"])
    let arabicHijri = arabic.hijri(date, dayOffset: 0)
    #expect([arabicHijri.day, arabicHijri.month, arabicHijri.year] == ["١٦", "ذو الحجة", "١٤٤٧"])
    for language in AppLanguage.allCases where language != .system {
      let text = SalahText(locale: language.locale, timeZone: Fixture.timeZone)
      let year = text.hijri(date, dayOffset: 0).year
      #expect(year == text.digits(1447), "\(language): \(year)")
    }
    #expect(english.gregorianDate(date) == "Tuesday, June 2, 2026")
    #expect(arabic.gregorianDate(date) == "الثلاثاء، ٢ يونيو ٢٠٢٦")
    #expect(french.gregorianDate(date) == "mardi 2 juin 2026")
  }

  /// A region that counts in Hijri, such as Saudi Arabia, still gets the Gregorian date
  /// beside the Hijri one, not the Hijri date twice. Other calendars stay the locale's own.
  @Test func theCivilDateIsGregorianWhereTheRegionCountsInHijri() {
    let date = Fixture.date(13, 19)
    let saudi = SalahText(locale: Locale(identifier: "ar_SA"), timeZone: Fixture.timeZone)
    #expect(saudi.gregorianDate(date).contains("يونيو"))
    let saudiEnglish = SalahText(locale: Locale(identifier: "en_SA"), timeZone: Fixture.timeZone)
    #expect(saudiEnglish.gregorianDate(date).contains("2 June 2026"))
    let persian = SalahText(locale: Locale(identifier: "fa_IR"), timeZone: Fixture.timeZone)
    #expect(persian.gregorianDate(date).contains("خرداد"))
  }

  /// Dates from a template, and ranges of them, use the same calendar as the full date.
  @Test func civilDatesAndRangesUseTheFullDatesCalendar() {
    let start = Fixture.date(13, 19)
    let end = start.addingTimeInterval(6 * 86_400)
    let saudiEnglish = SalahText(locale: Locale(identifier: "en_SA"), timeZone: Fixture.timeZone)
    #expect(saudiEnglish.civilDate(start, template: "EEEE d MMMM yyyy").contains("June 2026"))
    #expect(
      saudiEnglish.civilRange(from: start, to: end, template: "d MMMM yyyy").contains("June 2026"))
    let saudi = SalahText(locale: Locale(identifier: "ar_SA"), timeZone: Fixture.timeZone)
    #expect(saudi.civilDate(start, template: "d MMMM yyyy").contains("يونيو"))
    #expect(saudi.civilRange(from: start, to: end, template: "d MMMM yyyy").contains("يونيو"))
    let persian = SalahText(locale: Locale(identifier: "fa_IR"), timeZone: Fixture.timeZone)
    #expect(persian.civilDate(start, template: "d MMMM yyyy").contains("خرداد"))
  }
}

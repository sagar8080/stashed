import Testing
@testable import FinanceCore

@Test(arguments: [
    ("SQ *BLUE BOTTLE COFFEE #0423 OAKLAND CA", "Blue Bottle Coffee"),
    ("TST* JOE'S PIZZA 1234 BROOKLYN NY", "Joe's Pizza"),
    ("TARGET T-1234 SAN JOSE CA", "Target"),
    ("PAYPAL *SPOTIFY 4029357733", "Spotify"),
    ("CHECKCARD 0123 STARBUCKS STORE 12345 SEATTLE WA", "Starbucks"),
    ("PURCHASE AUTHORIZED ON 01/02 SHELL OIL 57444 AUSTIN TX", "Shell Oil"),
    ("NETFLIX.COM 866-579-7172", "Netflix.com"),
    ("UBER *TRIP HELP.UBER.COM", "Uber Trip"),
    ("AMZN MKTP US*2K4L71Q90", "Amzn Mktp US"),
    ("CVS/PHARMACY #08123", "CVS/Pharmacy"),
    ("Whole Foods Market", "Whole Foods Market"),
    ("APPLE TV+", "Apple TV+"),
    ("ACME CORP PAYROLL PPD ID: 1234567890", "Acme Corp Payroll"),
])
func bankDescriptorsBecomeReadableNames(raw: String, expected: String) {
    #expect(MerchantName.display(raw) == expected)
}

@Test func oneMerchantGroupsUnderOneKeyWhateverItsDescriptor() {
    #expect(MerchantName.key("NETFLIX.COM 866-579-7172") == "netflix.com")
    #expect(MerchantName.key("NETFLIX.COM LOS GATOS CA") == "netflix.com")
    #expect(MerchantName.key("Netflix.com") == "netflix.com")
    #expect(MerchantName.key("SQ *BLUE BOTTLE COFFEE #0423 OAKLAND CA") == MerchantName.key("Blue Bottle Coffee"))
    #expect(MerchantName.key("UBER *TRIP HELP.UBER.COM") != MerchantName.key("UBER *EATS HELP.UBER.COM"))
    #expect(MerchantName.key("APPLE.COM/BILL 866-712-7753 CA") == "apple.com")
}

@Test func namesAndReferencesInACHAddendaAreDropped() {
    let raw = "ZELLE PAYMENT TO JANE DOE INDN:JANE DOE CO ID:9000123456 WEB"
    let name = MerchantName.display(raw)
    #expect(!name.contains("9000123456"))
    #expect(MerchantName.core("ONLINE TRANSFER REF #IB0423XYZ TO SAVINGS").contains("IB0423XYZ") == false)
}

@Test(arguments: [
    ("ACME CORP DES:PAYROLL ID:4471882 INDN:JANE DOE CO ID:9001234567 PPD", "Acme Corp Payroll"),
    ("HARBOR UTILITIES DES:BILLPAY ID: INDN:JANE DOE CO ID:XXXXX12345 WEB", "Harbor Utilities Billpay"),
    ("Joe's: the diner", "Joe's: the diner"),
    ("NORTH BOOKS SEATTLE WA", "NORTH BOOKS SEATTLE WA"),
])
func bankCodesAreLeftOutOfReadableNames(raw: String, expected: String) {
    #expect(MerchantName.readable(raw) == expected)
}

@Test func emptyOrNumericDescriptorsFallBackToTheirText() {
    #expect(MerchantName.display("  ") == "")
    #expect(MerchantName.key("12345").isEmpty == false)
}

@Test func initialsComeFromTheFirstTwoWords() {
    #expect(MerchantName.initials("Blue Bottle Coffee") == "BB")
    #expect(MerchantName.initials("The Daily Grind") == "DG")
    #expect(MerchantName.initials("Netflix") == "N")
    #expect(MerchantName.initials("Trader Joe's") == "TJ")
    #expect(MerchantName.initials("7-Eleven") == "7E")
    #expect(MerchantName.initials("The") == "T")
    #expect(MerchantName.initials(" * ") == nil && MerchantName.initials("") == nil)
}

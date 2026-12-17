import FinanceCore
import Foundation

/// Convert Plaid's v1 and v2 evidence into ledger categories.
/// The amount has already been converted to the ledger's sign convention.
/// See https://plaid.com/docs/transactions/pfc-migration/
enum PlaidCategorization {
    static func category(merchant: String, name: String, amount: Decimal, account: AccountKind,
                         primary: String?, detailed: String?, confidence: String?, code: String?) -> String {
        // A missing confidence is normal for older integrations. Explicit
        // LOW or UNKNOWN predictions don't establish a transaction's purpose.
        let trusted = confidence == nil || confidence == "HIGH" || confidence == "VERY_HIGH"
        let usable = trusted || confidence == "MEDIUM"
        let supplied = primary ?? ""
        let detail = usable && (supplied.isEmpty || detailed?.hasPrefix(supplied + "_") == true) ? detailed ?? "" : ""
        let group = usable ? (supplied.isEmpty ? primaryForDetail(detail) : supplied) : ""

        // The enriched merchant can omit payment and refund wording. Keep
        // this evidence local to classification, separate from the display name.
        func words(_ text: String) -> String {
            " " + text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
        }
        let text = words(name) + (merchant == name ? "" : words(merchant))
        func mentions(_ phrases: String...) -> Bool { phrases.contains { text.contains(" " + $0 + " ") } }
        let paymentApp = mentions("venmo", "zelle", "cash app", "paypal", "apple cash") ||
            detailed == "TRANSFER_OUT_TRANSFER_OUT_FROM_APPS" || detailed == "TRANSFER_IN_TRANSFER_IN_FROM_APPS"
        let savings = mentions("savings", "hysa", "sav")
        let transfer = mentions("transfer", "xfer", "trnsfr")
        let interest = amount < 0 || account == .credit || account == .loan ? "Interest Charges" : "Interest"
        let expense = spending(group, detail: detail, paymentApp: paymentApp)

        // Keep adjustments in their original spending category when possible.
        if amount > 0 && mentions("reimbursement", "reimbursed", "reimburse") { return "Reimbursements" }
        if detail == "INCOME_TAX_REFUND" || (amount > 0 && mentions("tax refund")) { return "Taxes" }
        if group == "BANK_FEES" { return detail == "BANK_FEES_INTEREST_CHARGE" ? "Interest Charges" : "Fees" }
        if detail == "INCOME_INTEREST_EARNED" { return interest }
        if code == "refund" || (amount > 0 && mentions("refund", "refunded", "chargeback", "charge reversal", "purchase reversal")) {
            return expense ?? "Refunds"
        }

        // A specific movement description can rescue a mislabelled payment.
        // Generic autopay, interest and fee words cannot replace a Plaid category.
        let cardCredit = account == .credit && amount > 0
        let paymentDirection = account == .credit ? amount > 0 : amount < 0
        if !paymentApp && code != "purchase" && !mentions("fee", "fees", "interest") {
            if paymentDirection && ((trusted && detail == "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT") ||
                text == " card payment " ||
                mentions("credit card payment", "credit card autopay", "cardmember payment", "amex epayment") ||
                (cardCredit && mentions("payment thank you", "payment received"))) {
                return "Credit Card Payment"
            }
            if transfer && savings { return "Savings transfer" }
            if mentions("internal transfer", "transfer to checking", "transfer from checking", "transfer to chk", "transfer from chk") {
                return account == .savings ? "Savings transfer" : "Transfer"
            }
        }

        if let expense { return expense }
        if group == "INCOME" {
            // A debit can only reduce pay when the bank identifies a reversal.
            guard (amount > 0 && account != .credit && account != .loan) ||
                (amount < 0 && mentions("reversal", "reversed", "correction")) else {
                return code == "purchase" && !paymentApp ? "Unclassified purchases" : "Uncategorized"
            }
            switch detail {
            case "INCOME_SALARY", "INCOME_WAGES": return "Paycheck"
            case "INCOME_DIVIDENDS": return "Dividends"
            case "INCOME_RENTAL": return "Rental Income"
            case "INCOME_GIG_ECONOMY", "INCOME_CONTRACTOR": return "Business Income"
            default: return paymentApp ? "Uncategorized" : "Income"
            }
        }
        if group == "LOAN_PAYMENTS" {
            switch detail {
            case "LOAN_PAYMENTS_CAR_PAYMENT": return "Car Payment"
            case "LOAN_PAYMENTS_MORTGAGE_PAYMENT": return "Mortgage"
            default: return "Loan Payment" // Preserve unknown principal/interest splits for review.
            }
        }
        if group == "LOAN_DISBURSEMENTS" || detail == "TRANSFER_IN_CASH_ADVANCES_AND_LOANS" {
            return "Transfer"
        }

        // Generic wires, payments through apps, and transfers between unspecified
        // accounts do not establish ownership. Matching can resolve a second leg.
        if paymentApp {
            if amount < 0 && mentions("rent") { return "Rent" }
            if amount < 0 && mentions("dinner", "lunch", "breakfast") { return "Dining" }
            return "Uncategorized"
        }
        let directed = (amount > 0 && group == "TRANSFER_IN") || (amount < 0 && group == "TRANSFER_OUT")
        if directed && trusted {
            switch detail {
            case "TRANSFER_IN_SAVINGS", "TRANSFER_OUT_SAVINGS": return "Savings transfer"
            case "TRANSFER_IN_INVESTMENT_AND_RETIREMENT_FUNDS", "TRANSFER_OUT_INVESTMENT_AND_RETIREMENT_FUNDS":
                return "Investments"
            case "TRANSFER_OUT_WITHDRAWAL": return "Cash & ATM"
            default: break
            }
        }

        // A confirmed purchase without a usable category stays visible as
        // spending and is eligible for optional on-device categorization.
        if code == "purchase" { return "Unclassified purchases" }
        if code == "interest" { return interest }
        if ["bank charge", "late fee", "membership fee", "returned item fee"].contains(code ?? "") { return "Fees" }
        if cardCredit && mentions("payment", "pmt", "autopay") { return "Credit Card Payment" }
        if group == "TRANSFER_IN" || group == "TRANSFER_OUT" { return "Uncategorized" }

        // Only fall back to merchant wording for rows without usable bank evidence.
        let description = MerchantCategorizer.category(merchant: name, amount: amount)
        let guess = description == "Uncategorized" && merchant != name
            ? MerchantCategorizer.category(merchant: merchant, amount: amount) : description
        if guess == "Fees" || (mentions("fee", "fees") && (transfer || savings)) { return "Fees" }
        if guess == "Interest" || (mentions("interest") && (savings || account == .savings)) { return interest }
        if paymentDirection && guess == "Credit Card Payment" { return guess }
        if SpendingCategory.isTransfer(guess) || (amount < 0 && SpendingCategory.isDeclaredIncome(guess)) {
            return "Uncategorized"
        }
        return guess
    }

    // A missing primary can still carry a usable detail. Resolve broad and
    // miscellaneous details to their parent, never a more specific merchant guess.
    private static let spendingGroups = [
        "FOOD_AND_DRINK": "Food & Drink", "ENTERTAINMENT": "Entertainment",
        "GENERAL_MERCHANDISE": "Shopping", "HOME_IMPROVEMENT": "Home Maintenance",
        "MEDICAL": "Health", "PERSONAL_CARE": "Personal Care",
        "TRANSPORTATION": "Transport", "TRAVEL": "Travel", "RENT_AND_UTILITIES": "Utilities",
        "GENERAL_SERVICES": "General Services", "GOVERNMENT_AND_NON_PROFIT": "Government & Nonprofits"
    ]

    private static let groups = Array(spendingGroups.keys) + [
        "INCOME", "BANK_FEES", "LOAN_PAYMENTS", "LOAN_DISBURSEMENTS", "TRANSFER_IN", "TRANSFER_OUT"
    ]

    private static func primaryForDetail(_ detail: String) -> String {
        guard !detail.isEmpty else { return "" }
        return groups.first { detail.hasPrefix($0 + "_") } ?? ""
    }

    private static func spending(_ group: String, detail: String, paymentApp: Bool) -> String? {
        if let category = detailedSpending(detail) { return category }
        if paymentApp && (group == "GENERAL_SERVICES" || group == "GOVERNMENT_AND_NON_PROFIT") { return nil }
        return spendingGroups[group]
    }

    /// Refining a separate statement's explicit catch-all requires stronger
    /// evidence than a merchant guess or a primary category alone.
    static func confirmsExpense(_ category: String, primary: String?, detailed: String?, confidence: String?) -> Bool {
        guard confidence == nil || confidence == "HIGH" || confidence == "VERY_HIGH", let detailed else { return false }
        if let primary, !primary.isEmpty, !detailed.hasPrefix(primary + "_") { return false }
        return detailedSpending(detailed) == category
    }

    private static func detailedSpending(_ detail: String) -> String? {
        switch detail {
        case "HOME_IMPROVEMENT_HARDWARE": return "Hardware"
        case "HOME_IMPROVEMENT_SECURITY": return "Home Security"
        case "HOME_IMPROVEMENT_REPAIR_AND_MAINTENANCE": return "Home Maintenance"
        case "ENTERTAINMENT_CASINOS_AND_GAMBLING": return "Gambling"
        case "FOOD_AND_DRINK_VENDING_MACHINES": return "Vending Machines"
        case "GENERAL_MERCHANDISE_CONVENIENCE_STORES": return "Convenience Stores"
        case "GENERAL_MERCHANDISE_DEPARTMENT_STORES": return "Department Stores"
        case "GENERAL_MERCHANDISE_DISCOUNT_STORES": return "Discount Stores"
        case "GENERAL_MERCHANDISE_OFFICE_SUPPLIES": return "Office Supplies"
        case "GENERAL_MERCHANDISE_ONLINE_MARKETPLACES": return "Online Marketplaces"
        case "GENERAL_MERCHANDISE_SPORTING_GOODS": return "Sporting Goods"
        case "GENERAL_MERCHANDISE_SUPERSTORES": return "Superstores"
        case "GENERAL_MERCHANDISE_TOBACCO_AND_VAPE": return "Tobacco & Vape"
        case "MEDICAL_NURSING_CARE": return "Nursing Care"
        case "PERSONAL_CARE_HAIR_AND_BEAUTY": return "Hair & Beauty"
        case "PERSONAL_CARE_LAUNDRY_AND_DRY_CLEANING": return "Laundry & Dry Cleaning"
        case "TRANSPORTATION_BIKES_AND_SCOOTERS": return "Bikes & Scooters"
        case "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY": return "Gas & Electricity"
        case "RENT_AND_UTILITIES_SEWAGE_AND_WASTE_MANAGEMENT": return "Sewer & Waste"
        case "FOOD_AND_DRINK_GROCERIES": return "Groceries"
        case "FOOD_AND_DRINK_COFFEE": return "Coffee"
        case "FOOD_AND_DRINK_BEER_WINE_AND_LIQUOR": return "Bars"
        case "FOOD_AND_DRINK_FAST_FOOD", "FOOD_AND_DRINK_RESTAURANT": return "Dining"
        case "ENTERTAINMENT_TV_AND_MOVIES", "ENTERTAINMENT_MUSIC_AND_AUDIO": return "Movies & Music"
        case "ENTERTAINMENT_VIDEO_GAMES": return "Games"
        case "ENTERTAINMENT_SPORTING_EVENTS_AMUSEMENT_PARKS_AND_MUSEUMS": return "Events"
        case "GENERAL_MERCHANDISE_BOOKSTORES_AND_NEWSSTANDS": return "Books"
        case "GENERAL_MERCHANDISE_CLOTHING_AND_ACCESSORIES": return "Clothing"
        case "GENERAL_MERCHANDISE_ELECTRONICS": return "Electronics"
        case "GENERAL_MERCHANDISE_GIFTS_AND_NOVELTIES": return "Gifts"
        case "GENERAL_MERCHANDISE_PET_SUPPLIES", "MEDICAL_VETERINARY_SERVICES": return "Pets"
        case "HOME_IMPROVEMENT_FURNITURE": return "Furniture"
        case "MEDICAL_DENTAL_CARE": return "Dental"
        case "MEDICAL_EYE_CARE": return "Vision"
        case "MEDICAL_PHARMACIES_AND_SUPPLEMENTS": return "Pharmacy"
        case "MEDICAL_PRIMARY_CARE": return "Doctor"
        case "PERSONAL_CARE_GYMS_AND_FITNESS_CENTERS": return "Fitness"
        case "GENERAL_SERVICES_ACCOUNTING_AND_FINANCIAL_PLANNING": return "Accounting & Financial Planning"
        case "GENERAL_SERVICES_AUTOMOTIVE": return "Car Maintenance"
        case "GENERAL_SERVICES_CHILDCARE": return "Childcare"
        case "GENERAL_SERVICES_CONSULTING_AND_LEGAL": return "Legal & Consulting"
        case "GENERAL_SERVICES_EDUCATION": return "Education"
        case "GENERAL_SERVICES_INSURANCE": return "Insurance"
        case "GENERAL_SERVICES_POSTAGE_AND_SHIPPING": return "Postage & Shipping"
        case "GENERAL_SERVICES_STORAGE": return "Storage"
        case "GOVERNMENT_AND_NON_PROFIT_DONATIONS": return "Charity"
        case "GOVERNMENT_AND_NON_PROFIT_GOVERNMENT_DEPARTMENTS_AND_AGENCIES": return "Government Services"
        case "GOVERNMENT_AND_NON_PROFIT_TAX_PAYMENT": return "Taxes"
        case "TRANSPORTATION_GAS": return "Gas"
        case "TRANSPORTATION_PARKING", "TRANSPORTATION_TOLLS": return "Parking & Tolls"
        case "TRANSPORTATION_PUBLIC_TRANSIT": return "Public Transit"
        case "TRANSPORTATION_TAXIS_AND_RIDE_SHARES": return "Rideshare"
        case "TRAVEL_FLIGHTS": return "Flights"
        case "TRAVEL_LODGING": return "Hotels"
        case "TRAVEL_RENTAL_CARS": return "Car Rental"
        case "RENT_AND_UTILITIES_INTERNET_AND_CABLE": return "Internet"
        case "RENT_AND_UTILITIES_RENT": return "Rent"
        case "RENT_AND_UTILITIES_TELEPHONE": return "Phone"
        case "RENT_AND_UTILITIES_WATER": return "Water"
        default: return nil
        }
    }
}

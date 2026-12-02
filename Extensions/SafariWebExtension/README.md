# Stashed Shopping for Safari

1. Build and run the **Stashed** macOS app from its Xcode project.
2. Open **Safari → Settings → Extensions** and enable **Stashed Shopping**. For a local development build, Safari may require **Developer → Allow unsigned extensions** in Safari Settings. Enable **Show features for web developers** under Advanced to display Developer settings.
3. Visit a store, open the Stashed Shopping toolbar button, enter a purchase price in USD and select a category. Choose **Compare in Stashed** to review the purchase in the desktop app.

Safari grants access to the active tab when you invoke the toolbar button. If the tab navigates to a different hostname while the popup is open, review the updated hostname and select **Compare in Stashed** again. The popup sends the entered USD price, category and hostname through Safari’s native messaging API. The containing app validates these fields again before displaying the estimate. [Apple’s native messaging documentation](https://developer.apple.com/documentation/safariservices/messaging-between-the-app-and-javascript-in-a-safari-web-extension)

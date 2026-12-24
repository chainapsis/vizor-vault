import { origin } from "../routes";
import Search from "../components/search";
import { RootProvider } from "fumadocs-ui/provider/next";
import "./style.css";
export const metadata = {
  metadataBase: new URL(origin),
  applicationName: "Vizor Vault",
};
export default function Layout({ children }) {
  return (
    <html lang="en" suppressHydrationWarning>
      <body>
        <RootProvider search={{ SearchDialog: Search }}>
          {children}
        </RootProvider>
      </body>
    </html>
  );
}

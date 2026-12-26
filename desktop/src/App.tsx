import { DialogHost } from "./components/menus/Dialogs";
import { LoginScreen } from "./components/LoginScreen";
import { Shell } from "./components/shell/Shell";
import { ToastHost } from "./components/ui/feedback";
import { MenuHost } from "./components/ui/Menu";
import { TooltipHost } from "./components/ui/Tooltip";
import { CadenceProvider, useSession } from "./state/CadenceContext";
import type { CadenceApp } from "./state/app";

function Window() {
  const { account } = useSession();
  return (
    <>
      {account ? <Shell /> : <LoginScreen />}
      <MenuHost />
      <DialogHost />
      <ToastHost />
      <TooltipHost />
    </>
  );
}

export function App({ app }: { app?: CadenceApp }) {
  return (
    <CadenceProvider app={app}>
      <Window />
    </CadenceProvider>
  );
}

export default App;

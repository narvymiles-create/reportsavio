import { createRoot } from "react-dom/client";
import App from "./App.tsx";
import "./index.css";
import { installImageUploadGuard } from "./lib/safeImage";
import { toast } from "@/hooks/use-toast";

installImageUploadGuard((msg) => toast({ title: "Upload blocked", description: msg, variant: "destructive" }));

createRoot(document.getElementById("root")!).render(<App />);

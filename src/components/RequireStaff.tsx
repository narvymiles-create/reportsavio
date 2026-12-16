import { Navigate, useLocation, useNavigate } from "react-router-dom";
import { Loader2 } from "lucide-react";
import { useAuth } from "@/contexts/AuthContext";
import { Button } from "@/components/ui/button";

/** Allows school administrators and linked teacher accounts, without creating a school for teachers. */
export function RequireStaff({ children }: { children: React.ReactNode }) {
  const { user, isAdmin, isTeacher, isSuperAdmin, schoolId, loading, signOut } = useAuth();
  const location = useLocation();
  const navigate = useNavigate();
  if (loading) return <div className="min-h-screen flex items-center justify-center"><Loader2 className="h-8 w-8 animate-spin text-primary" /></div>;
  if (!user) return <Navigate to="/auth" state={{ from: location }} replace />;
  if (!schoolId || (!isAdmin && !isTeacher && !isSuperAdmin)) {
    return (
      <div className="min-h-screen flex items-center justify-center p-6">
        <div className="max-w-md text-center space-y-4">
          <h1 className="text-2xl font-semibold">No school marks-entry access</h1>
          <p className="text-muted-foreground">Ask your school administrator to link your teacher profile and assign your classes and subjects.</p>
          <Button onClick={async () => { await signOut(); navigate("/auth", { replace: true }); }}>Go to login</Button>
        </div>
      </div>
    );
  }
  return <>{children}</>;
}

using System;
using System.Windows.Forms;

class KeyboardLayoutNames
{
    static int Main()
    {
        try
        {
            Check(InputLanguage.CurrentInputLanguage);
            foreach (InputLanguage language in InputLanguage.InstalledInputLanguages)
                Check(language);
            return 0;
        }
        catch (Exception exception)
        {
            Console.Error.WriteLine(exception);
            return 1;
        }
    }

    static void Check(InputLanguage language)
    {
        Console.WriteLine("{0:X}: {1} / {2}", language.Handle.ToInt64(),
            language.Culture.Name, language.LayoutName);
    }
}
